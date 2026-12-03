`timescale 1ns / 1ps

/*
 * Read-only draw frontend.
 *
 * Draw records and model vertices are consumed from DDR, but transformed
 * vertices and assembled primitives never make an intermediate round-trip
 * through DDR. Every post-clip triangle is emitted as one header token and
 * three extended screen-vertex tokens directly to the tile renderer.
 */
module mygpu_geometry_frontend #(
    parameter integer VARYING_EXTRA_PRECISION = 0,
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer M_AXI_ID_WIDTH = 4
) (
    input wire clk,
    input wire resetn,
    input wire start,
    input wire [63:0] source_vertex_base,
    input wire [31:0] source_vertex_count,
    input wire [63:0] source_draw_base,
    input wire [31:0] source_draw_count,
    input wire [31:0] expected_triangle_count,
    output reg busy,
    output reg done,
    output reg error,
    output reg [31:0] output_vertex_count,
    output reg [31:0] output_triangle_count,
    output reg [31:0] debug_clip_coord_saturations,
    output reg [31:0] debug_uv_saturations,
    output reg [31:0] debug_clip_distance_overflows,
    output reg [31:0] debug_clip_attribute_overflows,
    output reg [31:0] debug_clip_intersections,
    output reg [31:0] debug_clipped_primitives,
    output reg [31:0] debug_total_cycles,
    output reg [31:0] debug_vertex_read_cycles,
    output reg [31:0] debug_transform_cycles,
    output reg [31:0] debug_vertex_write_cycles,
    output reg [31:0] debug_primitive_read_cycles,
    output reg [31:0] debug_clip_cycles,
    output reg [31:0] debug_primitive_write_cycles,
    output reg [31:0] debug_axi_read_wait_cycles,
    output reg [31:0] debug_axi_write_wait_cycles,
    output reg [31:0] debug_vertex_cache_hits,
    output reg [31:0] debug_vertex_cache_misses,
    output reg [31:0] debug_axi_read_bursts,
    output reg [31:0] debug_axi_write_bursts,
    output wire vertex_phase_active,
    output wire primitive_phase_active,

    output reg stream_valid,
    input wire stream_ready,
    output reg [1:0] stream_kind,
    output reg [255:0] stream_data,

    output wire [M_AXI_ID_WIDTH-1:0] m_axi_arid,
    output reg [ADDR_WIDTH-1:0] m_axi_araddr,
    output reg [7:0] m_axi_arlen,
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
    output reg m_axi_rready
);

    localparam [1:0] AXI_RESP_OKAY = 2'b00;
    localparam [31:0] TOPOLOGY_TRIANGLES = 32'd0;
    localparam [31:0] TOPOLOGY_QUADS = 32'd1;
    localparam [31:0] TOPOLOGY_TRIANGLE_STRIP = 32'd2;
    localparam [31:0] TOPOLOGY_TRIANGLE_FAN = 32'd3;
    localparam [31:0] TOPOLOGY_POLYGON = 32'd4;
    localparam [31:0] MAX_OUTPUT_TRIANGLES = 32'd262144;

    localparam [6:0] ST_IDLE = 7'd0;
    localparam [6:0] ST_DRAW_AR = 7'd1;
    localparam [6:0] ST_DRAW_R = 7'd2;
    localparam [6:0] ST_DRAW_COUNT = 7'd3;
    localparam [6:0] ST_DRAW_COUNT_DIV = 7'd4;
    localparam [6:0] ST_DRAW_VALIDATE = 7'd5;
    localparam [6:0] ST_TRI_PREP = 7'd6;
    localparam [6:0] ST_VERTEX_LOOKUP = 7'd7;
    localparam [6:0] ST_VERTEX_AR = 7'd8;
    localparam [6:0] ST_VERTEX_R = 7'd9;
    localparam [6:0] ST_TRANSFORM_ISSUE = 7'd10;
    localparam [6:0] ST_TRANSFORM_WAIT = 7'd11;
    localparam [6:0] ST_TRI_DECIDE = 7'd12;
    localparam [6:0] ST_CLIP_START = 7'd13;
    localparam [6:0] ST_CLIP_WAIT = 7'd14;
    localparam [6:0] ST_CLIP_SELECT = 7'd15;
    localparam [6:0] ST_CLIP_READ_WAIT = 7'd16;
    localparam [6:0] ST_CLIP_VIEW_START = 7'd17;
    localparam [6:0] ST_CLIP_VIEW_WAIT = 7'd18;
    localparam [6:0] ST_EMIT_HEADER = 7'd19;
    localparam [6:0] ST_EMIT_V0 = 7'd20;
    localparam [6:0] ST_EMIT_V1 = 7'd21;
    localparam [6:0] ST_EMIT_V2 = 7'd22;
    localparam [6:0] ST_NEXT_TRI = 7'd23;
    localparam [6:0] ST_NEXT_DRAW = 7'd24;
    localparam [6:0] ST_FINISH = 7'd25;
    localparam [6:0] ST_VERTEX_CACHE_COMMIT = 7'd26;
    localparam [6:0] ST_DRAW_VALIDATE_CHECK = 7'd27;
    localparam [6:0] ST_DRAW_ADDR_WAIT = 7'd28;
    localparam [6:0] ST_TRANSFORM_COMMIT = 7'd29;
    localparam [6:0] ST_CLIP_RECORD_COMMIT = 7'd30;
    localparam [6:0] ST_DRAW_VALIDATE_COMMIT = 7'd31;

    reg [6:0] state;
    reg [1:0] debug_uv_event_count_q;
    reg [63:0] source_vertex_base_q;
    reg [31:0] source_vertex_count_q;
    reg [63:0] source_draw_base_q;
    reg [31:0] source_draw_count_q;
    reg [31:0] expected_triangle_count_q;
    reg [31:0] draw_index;
    reg [31:0] draws_remaining;
    reg [63:0] draw_record_addr;
    reg [1:0] fetch_slot;
    reg [31:0] fetch_source_index;
    wire draw_record_addr_add_valid;
    wire signed [63:0] draw_record_addr_add_value;
    mygpu_s64_add_pipeline draw_record_addr_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(state == ST_NEXT_DRAW && draws_remaining > 32'd1),
        .in_a($signed(draw_record_addr)),
        .in_b(64'sd112),
        .out_valid(draw_record_addr_add_valid),
        .out_value(draw_record_addr_add_value)
    );
    wire vertex_read_addr_valid;
    wire signed [63:0] vertex_read_addr_value;
    mygpu_s64_add_pipeline vertex_read_addr_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(state == ST_VERTEX_AR),
        .in_a($signed(source_vertex_base_q)),
        .in_b({{(ADDR_WIDTH-37){1'b0}}, fetch_source_index, 5'd0}),
        .out_valid(vertex_read_addr_valid),
        .out_value(vertex_read_addr_value)
    );
    reg [2:0] draw_read_beat;
    reg [31:0] draw_first_vertex;
    reg [31:0] draw_vertex_count;
    reg [31:0] draw_topology;
    reg [31:0] draw_pipeline_state;
    reg [511:0] draw_mvp;
    reg signed [31:0] draw_viewport_x;
    reg signed [31:0] draw_viewport_y;
    reg signed [31:0] draw_viewport_width;
    reg signed [31:0] draw_viewport_height;
    reg signed [31:0] draw_depth_range_near;
    reg signed [31:0] draw_depth_range_far;
    reg [31:0] draw_triangle_count;
    reg [31:0] draw_triangle_index;
    reg [31:0] draw_triangles_remaining;
    reg [31:0] draw_generated_triangle_limit;
    reg [32:0] draw_vertex_limit_ext;
    reg [32:0] draw_generated_triangle_limit_ext;
    reg draw_first_vertex_invalid_q;
    reg draw_vertex_limit_invalid_q;
    reg draw_triangle_count_invalid_q;
    reg draw_generated_triangle_limit_invalid_q;
    reg [31:0] generated_triangle_count;

    reg [31:0] count_dividend_shift;
    reg [31:0] count_div_quotient;
    reg [1:0] count_div_remainder;
    reg [5:0] count_div_iterations;
    wire [2:0] count_div_trial = {
        count_div_remainder, count_dividend_shift[31]};
    wire count_div_subtract = count_div_trial >= 3'd3;
    wire [1:0] count_div_remainder_next = count_div_subtract ?
        count_div_trial - 3'd3 : count_div_trial[1:0];
    wire [31:0] count_div_quotient_next = {
        count_div_quotient[30:0], count_div_subtract};

    (* EXTRACT_ENABLE = "NO" *) reg [31:0] assembled_i0;
    (* EXTRACT_ENABLE = "NO" *) reg [31:0] assembled_i1;
    (* EXTRACT_ENABLE = "NO" *) reg [31:0] assembled_i2;
    reg [31:0] assembled_i0_advance;
    reg [31:0] assembled_i1_advance;
    reg [31:0] assembled_i2_advance;
    reg [1:0] cache_access_slot_q;
    reg vertex_read_beat;
    reg signed [31:0] source_x;
    reg signed [31:0] source_y;
    reg signed [31:0] source_z;
    reg signed [31:0] source_u;
    reg signed [31:0] source_v;
    reg [31:0] source_color;
    reg [31:0] source_flags;

    reg cache_valid [0:3];
    reg [31:0] cache_tag [0:3];
    reg [255:0] cache_screen [0:3];
    reg signed [31:0] cache_clip_x [0:3];
    reg signed [31:0] cache_clip_y [0:3];
    reg signed [31:0] cache_clip_z [0:3];
    reg signed [31:0] cache_clip_w [0:3];
    reg signed [31:0] cache_source_u [0:3];
    reg signed [31:0] cache_source_v [0:3];
    reg [31:0] cache_color [0:3];
    reg [31:0] cache_flags [0:3];
    reg [5:0] cache_outcode [0:3];
    wire [1:0] cache_lookup_slot = fetch_source_index[1:0];
    wire cache_lookup_hit = cache_valid[cache_lookup_slot] &&
        cache_tag[cache_lookup_slot] == fetch_source_index;

    // End both cache lookup and transform-result selection at this local
    // register bank.  Neither a cache-tag comparator nor the transform FIFO
    // read pointer may directly qualify the wide cache/triangle write enables.
    reg vertex_result_cache_hit_q;
    reg vertex_result_transform_ok_q;
    reg [255:0] vertex_result_screen_q;
    reg signed [31:0] vertex_result_clip_x_q;
    reg signed [31:0] vertex_result_clip_y_q;
    reg signed [31:0] vertex_result_clip_z_q;
    reg signed [31:0] vertex_result_clip_w_q;
    reg signed [31:0] vertex_result_source_u_q;
    reg signed [31:0] vertex_result_source_v_q;
    reg [31:0] vertex_result_color_q;
    reg [31:0] vertex_result_flags_q;
    reg [5:0] vertex_result_outcode_q;

    reg [255:0] triangle_screen0;
    reg [255:0] triangle_screen1;
    reg [255:0] triangle_screen2;
    reg signed [31:0] triangle_clip_x0;
    reg signed [31:0] triangle_clip_y0;
    reg signed [31:0] triangle_clip_z0;
    reg signed [31:0] triangle_clip_w0;
    reg signed [31:0] triangle_clip_u0;
    reg signed [31:0] triangle_clip_v0;
    reg [31:0] triangle_color0;
    reg [31:0] triangle_flags0;
    reg [5:0] triangle_outcode0;
    reg signed [31:0] triangle_clip_x1;
    reg signed [31:0] triangle_clip_y1;
    reg signed [31:0] triangle_clip_z1;
    reg signed [31:0] triangle_clip_w1;
    reg signed [31:0] triangle_clip_u1;
    reg signed [31:0] triangle_clip_v1;
    reg [31:0] triangle_color1;
    reg [31:0] triangle_flags1;
    reg [5:0] triangle_outcode1;
    reg signed [31:0] triangle_clip_x2;
    reg signed [31:0] triangle_clip_y2;
    reg signed [31:0] triangle_clip_z2;
    reg signed [31:0] triangle_clip_w2;
    reg signed [31:0] triangle_clip_u2;
    reg signed [31:0] triangle_clip_v2;
    reg [31:0] triangle_color2;
    reg [31:0] triangle_flags2;
    reg [5:0] triangle_outcode2;

    reg [255:0] emit_vertex0;
    reg [255:0] emit_vertex1;
    reg [255:0] emit_vertex2;
    reg emitting_clipped;
    reg [3:0] clipped_vertex_count;
    reg [3:0] clipped_fan_index;
    reg [3:0] clipped_triangles_remaining;
    reg [1:0] clipped_vertex_slot;

    wire trivially_rejected =
        |(triangle_outcode0 & triangle_outcode1 & triangle_outcode2);
    wire trivially_accepted =
        (triangle_outcode0 | triangle_outcode1 | triangle_outcode2) == 6'd0;

    wire transform_in_ready;
    wire transform_out_valid;
    wire [31:0] transform_out_tag;
    wire [31:0] transform_out_color;
    wire [31:0] transform_out_flags;
    wire signed [31:0] transform_out_source_u;
    wire signed [31:0] transform_out_source_v;
    wire signed [15:0] transform_out_screen_x;
    wire signed [15:0] transform_out_screen_y;
    wire signed [31:0] transform_out_screen_z;
    wire [5:0] transform_out_outcode;
    wire signed [31:0] transform_out_clip_x;
    wire signed [31:0] transform_out_clip_y;
    wire signed [31:0] transform_out_clip_z;
    wire signed [31:0] transform_out_clip_w;
    wire signed [31:0] transform_out_inv_w;
    wire signed [31:0] transform_out_u_over_w;
    wire signed [8:0] transform_out_u_over_w_fraction;
    wire signed [8:0] transform_out_v_over_w_fraction;
    wire signed [8:0] transform_out_inv_w_fraction;
    wire transform_out_varying_fraction_valid;
    wire [51:0] transform_out_fraction = {
        transform_out_varying_fraction_valid,
        {{8{transform_out_inv_w_fraction[8]}}, transform_out_inv_w_fraction},
        {{8{transform_out_v_over_w_fraction[8]}}, transform_out_v_over_w_fraction},
        {{8{transform_out_u_over_w_fraction[8]}}, transform_out_u_over_w_fraction}
    };
    wire signed [31:0] transform_out_v_over_w;
    wire transform_out_error;
    wire transform_clip_saturation;
    wire transform_uv_saturation;
    wire [255:0] transformed_screen_record;

    reg clipper_start;
    reg [3:0] clipper_read_index;
    wire clipper_done;
    wire clipper_error;
    wire [3:0] clipper_vertex_count;
    wire signed [31:0] clipper_x;
    wire signed [31:0] clipper_y;
    wire signed [31:0] clipper_z;
    wire signed [31:0] clipper_w;
    wire signed [31:0] clipper_u;
    wire signed [31:0] clipper_v;
    wire [127:0] clipper_color_q16_16;
    wire clipper_distance_overflow_event;
    wire clipper_attribute_overflow_event;
    wire clipper_intersection_event;

    reg clipped_view_start;
    reg signed [31:0] clipped_x_q;
    reg signed [31:0] clipped_y_q;
    reg signed [31:0] clipped_z_q;
    reg signed [31:0] clipped_w_q;
    reg signed [31:0] clipped_u_q;
    reg signed [31:0] clipped_v_q;
    reg [127:0] clipped_color_q16_16;
    wire [31:0] clipped_color_bytes;
    reg signed [15:0] clipped_screen_x_q;
    reg signed [15:0] clipped_screen_y_q;
    reg signed [31:0] clipped_screen_z_q;
    reg signed [31:0] clipped_inv_w_q;
    reg signed [31:0] clipped_u_over_w_q;
    reg [51:0] clipped_fraction_q;
    wire signed [16:0] clipped_u_over_w_fraction;
    wire signed [16:0] clipped_v_over_w_fraction;
    wire signed [16:0] clipped_inv_w_fraction;
    wire clipped_varying_fraction_valid;
    reg signed [31:0] clipped_v_over_w_q;
    (* KEEP = "TRUE", EXTRACT_ENABLE = "NO" *)
    reg [31:0] clipped_packed_color_q;
    wire clipped_view_done;
    wire clipped_view_error;
    wire signed [15:0] clipped_screen_x;
    wire signed [15:0] clipped_screen_y;
    wire signed [31:0] clipped_screen_z;
    wire signed [31:0] clipped_inv_w;
    wire signed [31:0] clipped_u_over_w;
    wire signed [31:0] clipped_v_over_w;
    wire clipped_view_uv_saturation;

    wire read_address_handshake = m_axi_arvalid && m_axi_arready;
    wire read_handshake = m_axi_rvalid && m_axi_rready;
    wire stream_handshake = stream_valid && stream_ready;
    wire vertex_state = state == ST_VERTEX_LOOKUP ||
        state == ST_VERTEX_CACHE_COMMIT ||
        state == ST_VERTEX_AR || state == ST_VERTEX_R ||
        state == ST_TRANSFORM_ISSUE || state == ST_TRANSFORM_WAIT;
    wire clip_state = state == ST_TRI_DECIDE || state == ST_CLIP_START ||
        state == ST_CLIP_WAIT || state == ST_CLIP_SELECT ||
        state == ST_CLIP_READ_WAIT || state == ST_CLIP_VIEW_START ||
        state == ST_CLIP_VIEW_WAIT || state == ST_CLIP_RECORD_COMMIT;

    /*
     * Primitive topology selects data for the next assembler registers, never
     * their clock enables.  This prevents the 32-bit triangle index and its
     * parity decode from being replicated onto 96 CE pins after placement.
     */
    always @* begin
        assembled_i0_advance = assembled_i0;
        assembled_i1_advance = assembled_i1;
        assembled_i2_advance = assembled_i2;
        case (draw_topology)
            TOPOLOGY_TRIANGLES: begin
                assembled_i0_advance = assembled_i0 + 32'd3;
                assembled_i1_advance = assembled_i1 + 32'd3;
                assembled_i2_advance = assembled_i2 + 32'd3;
            end
            TOPOLOGY_QUADS: begin
                if (!draw_triangle_index[0]) begin
                    assembled_i1_advance = assembled_i2;
                    assembled_i2_advance = assembled_i2 + 32'd1;
                end else begin
                    assembled_i0_advance = assembled_i0 + 32'd4;
                    assembled_i1_advance = assembled_i0 + 32'd5;
                    assembled_i2_advance = assembled_i0 + 32'd6;
                end
            end
            TOPOLOGY_TRIANGLE_STRIP: begin
                if (!draw_triangle_index[0]) begin
                    assembled_i0_advance = assembled_i2;
                    assembled_i2_advance = assembled_i2 + 32'd1;
                end else begin
                    assembled_i1_advance = assembled_i2;
                    assembled_i2_advance = assembled_i2 + 32'd1;
                end
            end
            TOPOLOGY_TRIANGLE_FAN,
            TOPOLOGY_POLYGON: begin
                assembled_i1_advance = assembled_i2;
                assembled_i2_advance = assembled_i2 + 32'd1;
            end
            default: begin
            end
        endcase
    end

    // Round on the same edge that starts viewport processing for this vertex.
    // Keeping 16 integer bits preserves the original 32-bit Q16.16 add's wrap.
    genvar channel;
    generate
        for (channel = 0; channel < 4; channel = channel + 1) begin : clip_color
            wire [31:0] value = clipped_color_q16_16[channel*32 +: 32];
            reg [15:0] rounded_q;
            always @(posedge clk) begin
                if (clipped_view_start)
                    rounded_q <= value[31:16] + {15'b0, value[15]};
            end

            // The clipper supplies A,R,G,B starting at the low word; pack A at [31:24].
            assign clipped_color_bytes[(3-channel)*8 +: 8] =
                rounded_q[15] ? 8'h00 : (|rounded_q[14:8]) ? 8'hff : rounded_q[7:0];
        end
    endgenerate

    function [255:0] make_screen_record;
        input signed [15:0] x;
        input signed [15:0] y;
        input signed [31:0] z;
        input signed [31:0] u_over_w;
        input signed [31:0] v_over_w;
        input signed [31:0] inv_w;
        input [31:0] color;
        input [51:0] fraction;
        begin
            make_screen_record = {
                // Optional UVF1 extension occupies previously reserved words.
                // Low 192 bits retain their legacy meaning for diagnostics.
                fraction[51] ? 12'hf81 : 12'd0,
                fraction[51] ? fraction : 52'd0,
                color, inv_w, v_over_w, u_over_w, z, y, x
            };
        end
    endfunction

    function [255:0] make_header;
        input [31:0] color;
        input [22:0] pipeline_state;
        input texture_enable;
        input [11:0] texture_index;
        input [31:0] source_triangle;
        begin
            make_header = 256'd0;
            make_header[31:0] = color;
            make_header[54:32] = pipeline_state;
            make_header[55] = texture_enable;
            make_header[67:56] = texture_index;
            make_header[99:68] = source_triangle;
        end
    endfunction

    task load_triangle_vertex;
        input [1:0] slot;
        input [255:0] screen_record;
        input signed [31:0] clip_x;
        input signed [31:0] clip_y;
        input signed [31:0] clip_z;
        input signed [31:0] clip_w;
        input signed [31:0] clip_u;
        input signed [31:0] clip_v;
        input [31:0] color;
        input [31:0] flags;
        input [5:0] outcode;
        begin
            case (slot)
                2'd0: begin
                    triangle_screen0 <= screen_record;
                    triangle_clip_x0 <= clip_x;
                    triangle_clip_y0 <= clip_y;
                    triangle_clip_z0 <= clip_z;
                    triangle_clip_w0 <= clip_w;
                    triangle_clip_u0 <= clip_u;
                    triangle_clip_v0 <= clip_v;
                    triangle_color0 <= color;
                    triangle_flags0 <= flags;
                    triangle_outcode0 <= outcode;
                end
                2'd1: begin
                    triangle_screen1 <= screen_record;
                    triangle_clip_x1 <= clip_x;
                    triangle_clip_y1 <= clip_y;
                    triangle_clip_z1 <= clip_z;
                    triangle_clip_w1 <= clip_w;
                    triangle_clip_u1 <= clip_u;
                    triangle_clip_v1 <= clip_v;
                    triangle_color1 <= color;
                    triangle_flags1 <= flags;
                    triangle_outcode1 <= outcode;
                end
                default: begin
                    triangle_screen2 <= screen_record;
                    triangle_clip_x2 <= clip_x;
                    triangle_clip_y2 <= clip_y;
                    triangle_clip_z2 <= clip_z;
                    triangle_clip_w2 <= clip_w;
                    triangle_clip_u2 <= clip_u;
                    triangle_clip_v2 <= clip_v;
                    triangle_color2 <= color;
                    triangle_flags2 <= flags;
                    triangle_outcode2 <= outcode;
                end
            endcase
        end
    endtask

    task advance_vertex_fetch;
        begin
            if (fetch_slot == 2'd2) begin
                state <= ST_TRI_DECIDE;
            end else begin
                fetch_slot <= fetch_slot + 2'd1;
                fetch_source_index <= fetch_slot == 2'd0 ?
                    assembled_i1 : assembled_i2;
                state <= ST_VERTEX_LOOKUP;
            end
        end
    endtask

    assign vertex_phase_active = busy && vertex_state;
    assign primitive_phase_active = busy && !vertex_state;

    assign m_axi_arid = {M_AXI_ID_WIDTH{1'b1}};
    assign m_axi_arsize = 3'd4;
    assign m_axi_arburst = 2'b01;
    assign m_axi_arlock = 1'b0;
    assign m_axi_arcache = 4'b0011;
    assign m_axi_arprot = 3'b000;
    assign m_axi_arqos = 4'b0000;
    assign transformed_screen_record = make_screen_record(
        transform_out_screen_x, transform_out_screen_y,
        transform_out_screen_z, transform_out_u_over_w,
        transform_out_v_over_w, transform_out_inv_w,
        transform_out_color, transform_out_fraction);

    mygpu_vertex_transform_compact_stream #(
        .VARYING_EXTRA_PRECISION(VARYING_EXTRA_PRECISION)
    ) vertex_transform_stream (
        .clk(clk),
        .resetn(resetn && busy),
        .in_valid(state == ST_TRANSFORM_ISSUE),
        .in_ready(transform_in_ready),
        .in_tag(fetch_source_index),
        .in_x_q16_16(source_x),
        .in_y_q16_16(source_y),
        .in_z_q16_16(source_z),
        .in_u_q17_15(source_u),
        .in_v_q17_15(source_v),
        .in_color(source_color),
        .in_flags(source_flags),
        .in_mvp_q16_16(draw_mvp),
        .in_viewport_x(draw_viewport_x),
        .in_viewport_y(draw_viewport_y),
        .in_viewport_width(draw_viewport_width),
        .in_viewport_height(draw_viewport_height),
        .in_depth_range_near_q16_16(draw_depth_range_near),
        .in_depth_range_far_q16_16(draw_depth_range_far),
        .out_valid(transform_out_valid),
        .out_ready(state == ST_TRANSFORM_WAIT),
        .out_tag(transform_out_tag),
        .out_color(transform_out_color),
        .out_flags(transform_out_flags),
        .out_source_u(transform_out_source_u),
        .out_source_v(transform_out_source_v),
        .out_screen_x(transform_out_screen_x),
        .out_screen_y(transform_out_screen_y),
        .out_screen_z(transform_out_screen_z),
        .out_clip_outcode(transform_out_outcode),
        .out_clip_x(transform_out_clip_x),
        .out_clip_y(transform_out_clip_y),
        .out_clip_z(transform_out_clip_z),
        .out_clip_w(transform_out_clip_w),
        .out_inv_w(transform_out_inv_w),
        .out_u_over_w(transform_out_u_over_w),
        .out_v_over_w(transform_out_v_over_w),
        .out_inv_w_fraction(transform_out_inv_w_fraction),
        .out_u_over_w_fraction(transform_out_u_over_w_fraction),
        .out_v_over_w_fraction(transform_out_v_over_w_fraction),
        .out_varying_fraction_valid(transform_out_varying_fraction_valid),
        .out_error(transform_out_error),
        .out_clip_coord_saturation_event(transform_clip_saturation),
        .out_uv_saturation_event(transform_uv_saturation)
    );

    mygpu_homogeneous_clipper homogeneous_clipper (
        .clk(clk), .resetn(resetn), .start(clipper_start),
        .in_x0(triangle_clip_x0), .in_y0(triangle_clip_y0),
        .in_z0(triangle_clip_z0), .in_w0(triangle_clip_w0),
        .in_u0(triangle_clip_u0), .in_v0(triangle_clip_v0),
        .in_color0(triangle_color0),
        .in_x1(triangle_clip_x1), .in_y1(triangle_clip_y1),
        .in_z1(triangle_clip_z1), .in_w1(triangle_clip_w1),
        .in_u1(triangle_clip_u1), .in_v1(triangle_clip_v1),
        .in_color1(triangle_color1),
        .in_x2(triangle_clip_x2), .in_y2(triangle_clip_y2),
        .in_z2(triangle_clip_z2), .in_w2(triangle_clip_w2),
        .in_u2(triangle_clip_u2), .in_v2(triangle_clip_v2),
        .in_color2(triangle_color2),
        .read_index(clipper_read_index),
        .out_x(clipper_x), .out_y(clipper_y), .out_z(clipper_z),
        .out_w(clipper_w), .out_u(clipper_u), .out_v(clipper_v),
        .out_color(), .out_color_q16_16(clipper_color_q16_16),
        .vertex_count(clipper_vertex_count),
        .busy(), .done(clipper_done), .error(clipper_error),
        .distance_overflow_event(clipper_distance_overflow_event),
        .attribute_overflow_event(clipper_attribute_overflow_event),
        .intersection_event(clipper_intersection_event)
    );

    mygpu_viewport_transform #(
        .VARYING_EXTRA_PRECISION(VARYING_EXTRA_PRECISION)
    ) clipped_viewport_transform (
        .clk(clk), .resetn(resetn), .start(clipped_view_start),
        .clip_x(clipped_x_q), .clip_y(clipped_y_q),
        .clip_z(clipped_z_q), .clip_w(clipped_w_q),
        .u_q17_15(clipped_u_q), .v_q17_15(clipped_v_q),
        .viewport_x(draw_viewport_x), .viewport_y(draw_viewport_y),
        .viewport_width(draw_viewport_width),
        .viewport_height(draw_viewport_height),
        .depth_range_near_q16_16(draw_depth_range_near),
        .depth_range_far_q16_16(draw_depth_range_far),
        .busy(), .done(clipped_view_done), .error(clipped_view_error),
        .screen_x(clipped_screen_x), .screen_y(clipped_screen_y),
        .screen_z(clipped_screen_z), .inv_w(clipped_inv_w),
        .u_over_w(clipped_u_over_w), .v_over_w(clipped_v_over_w),
        .inv_w_fraction(clipped_inv_w_fraction),
        .u_over_w_fraction(clipped_u_over_w_fraction),
        .v_over_w_fraction(clipped_v_over_w_fraction),
        .varying_fraction_valid(clipped_varying_fraction_valid),
        .uv_saturation_event(clipped_view_uv_saturation)
    );

    integer cache_i;
    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            output_vertex_count <= 32'd0;
            output_triangle_count <= 32'd0;
            source_vertex_base_q <= 64'd0;
            source_vertex_count_q <= 32'd0;
            source_draw_base_q <= 64'd0;
            source_draw_count_q <= 32'd0;
            expected_triangle_count_q <= 32'd0;
            draw_index <= 32'd0;
            draws_remaining <= 32'd0;
            draw_record_addr <= 64'd0;
            draw_read_beat <= 3'd0;
            draw_first_vertex <= 32'd0;
            draw_vertex_count <= 32'd0;
            draw_topology <= 32'd0;
            draw_pipeline_state <= 32'd0;
            draw_mvp <= 512'd0;
            draw_viewport_x <= 32'sd0;
            draw_viewport_y <= 32'sd0;
            draw_viewport_width <= 32'sd0;
            draw_viewport_height <= 32'sd0;
            draw_depth_range_near <= 32'sd0;
            draw_depth_range_far <= 32'sd65536;
            draw_triangle_count <= 32'd0;
            draw_triangle_index <= 32'd0;
            draw_triangles_remaining <= 32'd0;
            draw_generated_triangle_limit <= 32'd0;
            draw_vertex_limit_ext <= 33'd0;
            draw_generated_triangle_limit_ext <= 33'd0;
            draw_first_vertex_invalid_q <= 1'b0;
            draw_vertex_limit_invalid_q <= 1'b0;
            draw_triangle_count_invalid_q <= 1'b0;
            draw_generated_triangle_limit_invalid_q <= 1'b0;
            generated_triangle_count <= 32'd0;
            count_dividend_shift <= 32'd0;
            count_div_quotient <= 32'd0;
            count_div_remainder <= 2'd0;
            count_div_iterations <= 6'd0;
            assembled_i0 <= 32'd0;
            assembled_i1 <= 32'd0;
            assembled_i2 <= 32'd0;
            fetch_slot <= 2'd0;
            fetch_source_index <= 32'd0;
            cache_access_slot_q <= 2'd0;
            vertex_result_cache_hit_q <= 1'b0;
            vertex_result_transform_ok_q <= 1'b0;
            vertex_read_beat <= 1'b0;
            source_x <= 32'sd0;
            source_y <= 32'sd0;
            source_z <= 32'sd0;
            source_u <= 32'sd0;
            source_v <= 32'sd0;
            source_color <= 32'd0;
            source_flags <= 32'd0;
            triangle_screen0 <= 256'd0;
            triangle_screen1 <= 256'd0;
            triangle_screen2 <= 256'd0;
            triangle_clip_x0 <= 32'sd0;
            triangle_clip_y0 <= 32'sd0;
            triangle_clip_z0 <= 32'sd0;
            triangle_clip_w0 <= 32'sd0;
            triangle_clip_u0 <= 32'sd0;
            triangle_clip_v0 <= 32'sd0;
            triangle_color0 <= 32'd0;
            triangle_flags0 <= 32'd0;
            triangle_outcode0 <= 6'd0;
            triangle_clip_x1 <= 32'sd0;
            triangle_clip_y1 <= 32'sd0;
            triangle_clip_z1 <= 32'sd0;
            triangle_clip_w1 <= 32'sd0;
            triangle_clip_u1 <= 32'sd0;
            triangle_clip_v1 <= 32'sd0;
            triangle_color1 <= 32'd0;
            triangle_flags1 <= 32'd0;
            triangle_outcode1 <= 6'd0;
            triangle_clip_x2 <= 32'sd0;
            triangle_clip_y2 <= 32'sd0;
            triangle_clip_z2 <= 32'sd0;
            triangle_clip_w2 <= 32'sd0;
            triangle_clip_u2 <= 32'sd0;
            triangle_clip_v2 <= 32'sd0;
            triangle_color2 <= 32'd0;
            triangle_flags2 <= 32'd0;
            triangle_outcode2 <= 6'd0;
            emit_vertex0 <= 256'd0;
            emit_vertex1 <= 256'd0;
            emit_vertex2 <= 256'd0;
            emitting_clipped <= 1'b0;
            clipped_vertex_count <= 4'd0;
            clipped_fan_index <= 4'd0;
            clipped_triangles_remaining <= 4'd0;
            clipped_vertex_slot <= 2'd0;
            clipper_start <= 1'b0;
            clipper_read_index <= 4'd0;
            clipped_view_start <= 1'b0;
            clipped_x_q <= 32'sd0;
            clipped_y_q <= 32'sd0;
            clipped_z_q <= 32'sd0;
            clipped_w_q <= 32'sd0;
            clipped_u_q <= 32'sd0;
            clipped_v_q <= 32'sd0;
            clipped_color_q16_16 <= 128'd0;
            clipped_screen_x_q <= 16'sd0;
            clipped_screen_y_q <= 16'sd0;
            clipped_screen_z_q <= 32'sd0;
            clipped_inv_w_q <= 32'sd0;
            clipped_u_over_w_q <= 32'sd0;
            clipped_fraction_q <= 52'd0;
            clipped_v_over_w_q <= 32'sd0;
            clipped_packed_color_q <= 32'd0;
            stream_valid <= 1'b0;
            stream_kind <= 2'd0;
            stream_data <= 256'd0;
            m_axi_araddr <= {ADDR_WIDTH{1'b0}};
            m_axi_arlen <= 8'd0;
            m_axi_arvalid <= 1'b0;
            m_axi_rready <= 1'b0;
            debug_clip_coord_saturations <= 32'd0;
            debug_uv_saturations <= 32'd0;
            debug_clip_distance_overflows <= 32'd0;
            debug_clip_attribute_overflows <= 32'd0;
            debug_clip_intersections <= 32'd0;
            debug_clipped_primitives <= 32'd0;
            debug_total_cycles <= 32'd0;
            debug_vertex_read_cycles <= 32'd0;
            debug_transform_cycles <= 32'd0;
            debug_vertex_write_cycles <= 32'd0;
            debug_primitive_read_cycles <= 32'd0;
            debug_clip_cycles <= 32'd0;
            debug_primitive_write_cycles <= 32'd0;
            debug_axi_read_wait_cycles <= 32'd0;
            debug_axi_write_wait_cycles <= 32'd0;
            debug_vertex_cache_hits <= 32'd0;
            debug_vertex_cache_misses <= 32'd0;
            debug_axi_read_bursts <= 32'd0;
            debug_axi_write_bursts <= 32'd0;
            for (cache_i = 0; cache_i < 4; cache_i = cache_i + 1) begin
                cache_valid[cache_i] <= 1'b0;
                cache_tag[cache_i] <= 32'd0;
                cache_screen[cache_i] <= 256'd0;
                cache_clip_x[cache_i] <= 32'sd0;
                cache_clip_y[cache_i] <= 32'sd0;
                cache_clip_z[cache_i] <= 32'sd0;
                cache_clip_w[cache_i] <= 32'sd0;
                cache_source_u[cache_i] <= 32'sd0;
                cache_source_v[cache_i] <= 32'sd0;
                cache_color[cache_i] <= 32'd0;
                cache_flags[cache_i] <= 32'd0;
                cache_outcode[cache_i] <= 6'd0;
            end
        end else begin
            clipper_start <= 1'b0;
            clipped_view_start <= 1'b0;

            if (busy) begin
                debug_total_cycles <= debug_total_cycles + 32'd1;
                if (vertex_state)
                    debug_vertex_read_cycles <=
                        debug_vertex_read_cycles + 32'd1;
                if (state == ST_TRANSFORM_ISSUE ||
                    state == ST_TRANSFORM_WAIT)
                    debug_transform_cycles <= debug_transform_cycles + 32'd1;
                if (state == ST_DRAW_AR || state == ST_DRAW_R ||
                    state == ST_DRAW_COUNT || state == ST_DRAW_COUNT_DIV ||
                    state == ST_DRAW_VALIDATE ||
                    state == ST_DRAW_VALIDATE_CHECK ||
                    state == ST_DRAW_VALIDATE_COMMIT ||
                    state == ST_TRI_PREP)
                    debug_primitive_read_cycles <=
                        debug_primitive_read_cycles + 32'd1;
                if (clip_state)
                    debug_clip_cycles <= debug_clip_cycles + 32'd1;
                if (m_axi_arvalid && !m_axi_arready)
                    debug_axi_read_wait_cycles <=
                        debug_axi_read_wait_cycles + 32'd1;
            end
            if (read_address_handshake)
                debug_axi_read_bursts <= debug_axi_read_bursts + 32'd1;
            if (transform_out_valid && state == ST_TRANSFORM_WAIT) begin
                if (transform_clip_saturation)
                    debug_clip_coord_saturations <=
                        debug_clip_coord_saturations + 32'd1;
            end
            if (debug_uv_event_count_q != 2'd0)
                debug_uv_saturations <= debug_uv_saturations +
                    {30'd0, debug_uv_event_count_q};
            if (clipper_distance_overflow_event)
                debug_clip_distance_overflows <=
                    debug_clip_distance_overflows + 32'd1;
            if (clipper_attribute_overflow_event)
                debug_clip_attribute_overflows <=
                    debug_clip_attribute_overflows + 32'd1;
            if (clipper_intersection_event)
                debug_clip_intersections <= debug_clip_intersections + 32'd1;

            case (state)
                ST_IDLE: begin
                    busy <= 1'b0;
                    m_axi_arvalid <= 1'b0;
                    m_axi_rready <= 1'b0;
                    stream_valid <= 1'b0;
                    if (start) begin
                        busy <= 1'b1;
                        done <= 1'b0;
                        error <= 1'b0;
                        output_vertex_count <= 32'd0;
                        output_triangle_count <= 32'd0;
                        source_vertex_base_q <= source_vertex_base;
                        source_vertex_count_q <= source_vertex_count;
                        source_draw_base_q <= source_draw_base;
                        source_draw_count_q <= source_draw_count;
                        expected_triangle_count_q <= expected_triangle_count;
                        draw_index <= 32'd0;
                        draws_remaining <= source_draw_count;
                        draw_record_addr <= source_draw_base;
                        generated_triangle_count <= 32'd0;
                        debug_clip_coord_saturations <= 32'd0;
                        debug_uv_saturations <= 32'd0;
                        debug_clip_distance_overflows <= 32'd0;
                        debug_clip_attribute_overflows <= 32'd0;
                        debug_clip_intersections <= 32'd0;
                        debug_clipped_primitives <= 32'd0;
                        debug_total_cycles <= 32'd0;
                        debug_vertex_read_cycles <= 32'd0;
                        debug_transform_cycles <= 32'd0;
                        debug_vertex_write_cycles <= 32'd0;
                        debug_primitive_read_cycles <= 32'd0;
                        debug_clip_cycles <= 32'd0;
                        debug_primitive_write_cycles <= 32'd0;
                        debug_axi_read_wait_cycles <= 32'd0;
                        debug_axi_write_wait_cycles <= 32'd0;
                        debug_vertex_cache_hits <= 32'd0;
                        debug_vertex_cache_misses <= 32'd0;
                        debug_axi_read_bursts <= 32'd0;
                        debug_axi_write_bursts <= 32'd0;
                        if (source_draw_count == 32'd0 ||
                            source_vertex_count == 32'd0 ||
                            expected_triangle_count == 32'd0) begin
                            error <= 1'b1;
                            state <= ST_FINISH;
                        end else begin
                            state <= ST_DRAW_AR;
                        end
                    end
                end

                ST_DRAW_AR: begin
                    if (!m_axi_arvalid) begin
                        m_axi_araddr <= draw_record_addr;
                        m_axi_arlen <= 8'd6;
                        m_axi_arvalid <= 1'b1;
                    end else if (read_address_handshake) begin
                        m_axi_arvalid <= 1'b0;
                        m_axi_rready <= 1'b1;
                        draw_read_beat <= 3'd0;
                        state <= ST_DRAW_R;
                    end
                end

                ST_DRAW_R: begin
                    if (read_handshake) begin
                        if (m_axi_rresp != AXI_RESP_OKAY ||
                            m_axi_rlast != (draw_read_beat == 3'd6) ||
                            m_axi_rid != {M_AXI_ID_WIDTH{1'b1}}) begin
                            m_axi_rready <= 1'b0;
                            error <= 1'b1;
                            state <= ST_FINISH;
                        end else begin
                            case (draw_read_beat)
                                3'd0: begin
                                    draw_first_vertex <= m_axi_rdata[31:0];
                                    draw_vertex_count <= m_axi_rdata[63:32];
                                    draw_topology <= m_axi_rdata[95:64];
                                    draw_pipeline_state <= m_axi_rdata[127:96];
                                end
                                3'd1: draw_mvp[127:0] <= m_axi_rdata;
                                3'd2: draw_mvp[255:128] <= m_axi_rdata;
                                3'd3: draw_mvp[383:256] <= m_axi_rdata;
                                3'd4: draw_mvp[511:384] <= m_axi_rdata;
                                3'd5: begin
                                    draw_viewport_x <= m_axi_rdata[31:0];
                                    draw_viewport_y <= m_axi_rdata[63:32];
                                    draw_viewport_width <= m_axi_rdata[95:64];
                                    draw_viewport_height <= m_axi_rdata[127:96];
                                end
                                default: begin
                                    draw_depth_range_near <= m_axi_rdata[31:0];
                                    draw_depth_range_far <= m_axi_rdata[63:32];
                                end
                            endcase
                            if (draw_read_beat == 3'd6) begin
                                m_axi_rready <= 1'b0;
                                state <= ST_DRAW_COUNT;
                            end else begin
                                draw_read_beat <= draw_read_beat + 3'd1;
                            end
                        end
                    end
                end

                ST_DRAW_COUNT: begin
                    case (draw_topology)
                        TOPOLOGY_TRIANGLES: begin
                            count_dividend_shift <= draw_vertex_count;
                            count_div_quotient <= 32'd0;
                            count_div_remainder <= 2'd0;
                            count_div_iterations <= 6'd32;
                            state <= ST_DRAW_COUNT_DIV;
                        end
                        TOPOLOGY_QUADS: begin
                            draw_triangle_count <=
                                (draw_vertex_count >> 2) << 1;
                            state <= ST_DRAW_VALIDATE;
                        end
                        TOPOLOGY_TRIANGLE_STRIP,
                        TOPOLOGY_TRIANGLE_FAN,
                        TOPOLOGY_POLYGON: begin
                            draw_triangle_count <= draw_vertex_count >= 32'd3 ?
                                draw_vertex_count - 32'd2 : 32'd0;
                            state <= ST_DRAW_VALIDATE;
                        end
                        default: begin
                            draw_triangle_count <= 32'd0;
                            state <= ST_DRAW_VALIDATE;
                        end
                    endcase
                end

                ST_DRAW_COUNT_DIV: begin
                    count_dividend_shift <=
                        {count_dividend_shift[30:0], 1'b0};
                    count_div_quotient <= count_div_quotient_next;
                    count_div_remainder <= count_div_remainder_next;
                    if (count_div_iterations == 6'd1) begin
                        draw_triangle_count <= count_div_quotient_next;
                        count_div_iterations <= 6'd0;
                        state <= ST_DRAW_VALIDATE;
                    end else begin
                        count_div_iterations <= count_div_iterations - 6'd1;
                    end
                end

                ST_DRAW_VALIDATE: begin
                    draw_vertex_limit_ext <=
                        {1'b0, draw_first_vertex} +
                        {1'b0, draw_vertex_count};
                    draw_generated_triangle_limit_ext <=
                        {1'b0, generated_triangle_count} +
                        {1'b0, draw_triangle_count};
                    draw_generated_triangle_limit <=
                        generated_triangle_count + draw_triangle_count;
                    draw_triangle_index <= 32'd0;
                    draw_triangles_remaining <= draw_triangle_count;
                    assembled_i0 <= draw_first_vertex;
                    assembled_i1 <= draw_first_vertex + 32'd1;
                    assembled_i2 <= draw_first_vertex + 32'd2;
                    state <= ST_DRAW_VALIDATE_CHECK;
                end

                ST_DRAW_VALIDATE_CHECK: begin
                    // Terminate each wide comparison at a local one-bit
                    // register. The following state combines only these flags,
                    // keeping carry chains and frontend error/FSM decode in
                    // separate 400 MHz cycles.
                    draw_first_vertex_invalid_q <=
                        draw_first_vertex > source_vertex_count_q;
                    draw_vertex_limit_invalid_q <=
                        draw_vertex_limit_ext[32] ||
                        draw_vertex_limit_ext[31:0] > source_vertex_count_q;
                    draw_triangle_count_invalid_q <=
                        draw_triangle_count == 32'd0;
                    draw_generated_triangle_limit_invalid_q <=
                        draw_generated_triangle_limit_ext[32] ||
                        draw_generated_triangle_limit_ext[31:0] >
                            expected_triangle_count_q;
                    state <= ST_DRAW_VALIDATE_COMMIT;
                end

                ST_DRAW_VALIDATE_COMMIT: begin
                    if (draw_first_vertex_invalid_q ||
                        draw_vertex_limit_invalid_q ||
                        draw_triangle_count_invalid_q ||
                        draw_generated_triangle_limit_invalid_q) begin
                        error <= 1'b1;
                        state <= ST_FINISH;
                    end else begin
                        for (cache_i = 0; cache_i < 4;
                             cache_i = cache_i + 1)
                            cache_valid[cache_i] <= 1'b0;
                        state <= ST_TRI_PREP;
                    end
                end

                ST_TRI_PREP: begin
                    fetch_slot <= 2'd0;
                    fetch_source_index <= assembled_i0;
                    state <= ST_VERTEX_LOOKUP;
                end

                ST_VERTEX_LOOKUP: begin
                    cache_access_slot_q <= cache_lookup_slot;
                    vertex_result_cache_hit_q <= cache_lookup_hit;
                    vertex_result_screen_q <=
                        cache_screen[cache_lookup_slot];
                    vertex_result_clip_x_q <=
                        cache_clip_x[cache_lookup_slot];
                    vertex_result_clip_y_q <=
                        cache_clip_y[cache_lookup_slot];
                    vertex_result_clip_z_q <=
                        cache_clip_z[cache_lookup_slot];
                    vertex_result_clip_w_q <=
                        cache_clip_w[cache_lookup_slot];
                    vertex_result_source_u_q <=
                        cache_source_u[cache_lookup_slot];
                    vertex_result_source_v_q <=
                        cache_source_v[cache_lookup_slot];
                    vertex_result_color_q <=
                        cache_color[cache_lookup_slot];
                    vertex_result_flags_q <=
                        cache_flags[cache_lookup_slot];
                    vertex_result_outcode_q <=
                        cache_outcode[cache_lookup_slot];
                    state <= ST_VERTEX_CACHE_COMMIT;
                end

                ST_VERTEX_CACHE_COMMIT: begin
                    if (vertex_result_cache_hit_q) begin
                        debug_vertex_cache_hits <=
                            debug_vertex_cache_hits + 32'd1;
                        load_triangle_vertex(
                            fetch_slot, vertex_result_screen_q,
                            vertex_result_clip_x_q,
                            vertex_result_clip_y_q,
                            vertex_result_clip_z_q,
                            vertex_result_clip_w_q,
                            vertex_result_source_u_q,
                            vertex_result_source_v_q,
                            vertex_result_color_q,
                            vertex_result_flags_q,
                            vertex_result_outcode_q);
                        advance_vertex_fetch();
                    end else begin
                        debug_vertex_cache_misses <=
                            debug_vertex_cache_misses + 32'd1;
                        state <= ST_VERTEX_AR;
                    end
                end

                ST_VERTEX_AR: begin
                    if (!m_axi_arvalid && vertex_read_addr_valid) begin
                        m_axi_araddr <= vertex_read_addr_value;
                        m_axi_arlen <= 8'd1;
                        m_axi_arvalid <= 1'b1;
                    end else if (read_address_handshake) begin
                        m_axi_arvalid <= 1'b0;
                        m_axi_rready <= 1'b1;
                        vertex_read_beat <= 1'b0;
                        state <= ST_VERTEX_R;
                    end
                end

                ST_VERTEX_R: begin
                    if (read_handshake) begin
                        if (m_axi_rresp != AXI_RESP_OKAY ||
                            m_axi_rlast != vertex_read_beat ||
                            m_axi_rid != {M_AXI_ID_WIDTH{1'b1}}) begin
                            m_axi_rready <= 1'b0;
                            error <= 1'b1;
                            state <= ST_FINISH;
                        end else if (!vertex_read_beat) begin
                            source_x <= m_axi_rdata[31:0];
                            source_y <= m_axi_rdata[63:32];
                            source_z <= m_axi_rdata[95:64];
                            source_u <= m_axi_rdata[127:96];
                            vertex_read_beat <= 1'b1;
                        end else begin
                            m_axi_rready <= 1'b0;
                            source_v <= m_axi_rdata[31:0];
                            source_color <= m_axi_rdata[63:32];
                            source_flags <= m_axi_rdata[95:64];
                            state <= ST_TRANSFORM_ISSUE;
                        end
                    end
                end

                ST_TRANSFORM_ISSUE: begin
                    if (transform_in_ready)
                        state <= ST_TRANSFORM_WAIT;
                end

                ST_TRANSFORM_WAIT: begin
                    if (transform_out_valid) begin
                        vertex_result_transform_ok_q <=
                            !transform_out_error &&
                            transform_out_tag == fetch_source_index;
                        vertex_result_screen_q <=
                            transformed_screen_record;
                        vertex_result_clip_x_q <= transform_out_clip_x;
                        vertex_result_clip_y_q <= transform_out_clip_y;
                        vertex_result_clip_z_q <= transform_out_clip_z;
                        vertex_result_clip_w_q <= transform_out_clip_w;
                        vertex_result_source_u_q <=
                            transform_out_source_u;
                        vertex_result_source_v_q <=
                            transform_out_source_v;
                        vertex_result_color_q <= transform_out_color;
                        vertex_result_flags_q <= transform_out_flags;
                        vertex_result_outcode_q <= transform_out_outcode;
                        state <= ST_TRANSFORM_COMMIT;
                    end
                end

                ST_TRANSFORM_COMMIT: begin
                    if (!vertex_result_transform_ok_q) begin
                        error <= 1'b1;
                        state <= ST_FINISH;
                    end else begin
                        cache_valid[cache_access_slot_q] <= 1'b1;
                        cache_tag[cache_access_slot_q] <= fetch_source_index;
                        cache_screen[cache_access_slot_q] <=
                            vertex_result_screen_q;
                        cache_clip_x[cache_access_slot_q] <=
                            vertex_result_clip_x_q;
                        cache_clip_y[cache_access_slot_q] <=
                            vertex_result_clip_y_q;
                        cache_clip_z[cache_access_slot_q] <=
                            vertex_result_clip_z_q;
                        cache_clip_w[cache_access_slot_q] <=
                            vertex_result_clip_w_q;
                        cache_source_u[cache_access_slot_q] <=
                            vertex_result_source_u_q;
                        cache_source_v[cache_access_slot_q] <=
                            vertex_result_source_v_q;
                        cache_color[cache_access_slot_q] <=
                            vertex_result_color_q;
                        cache_flags[cache_access_slot_q] <=
                            vertex_result_flags_q;
                        cache_outcode[cache_access_slot_q] <=
                            vertex_result_outcode_q;
                        load_triangle_vertex(
                            fetch_slot, vertex_result_screen_q,
                            vertex_result_clip_x_q,
                            vertex_result_clip_y_q,
                            vertex_result_clip_z_q,
                            vertex_result_clip_w_q,
                            vertex_result_source_u_q,
                            vertex_result_source_v_q,
                            vertex_result_color_q,
                            vertex_result_flags_q,
                            vertex_result_outcode_q);
                        advance_vertex_fetch();
                    end
                end

                ST_TRI_DECIDE: begin
                    if (trivially_rejected) begin
                        state <= ST_NEXT_TRI;
                    end else if (trivially_accepted) begin
                        if (output_triangle_count >= MAX_OUTPUT_TRIANGLES) begin
                            error <= 1'b1;
                            state <= ST_FINISH;
                        end else begin
                            emitting_clipped <= 1'b0;
                            emit_vertex0 <= triangle_screen0;
                            emit_vertex1 <= triangle_screen1;
                            emit_vertex2 <= triangle_screen2;
                            stream_kind <= 2'd0;
                            stream_data <= make_header(
                                triangle_color0,
                                draw_pipeline_state[22:0],
                                triangle_flags0[0],
                                triangle_flags0[15:4],
                                generated_triangle_count +
                                    draw_triangle_index);
                            stream_valid <= 1'b1;
                            state <= ST_EMIT_HEADER;
                        end
                    end else begin
                        debug_clipped_primitives <=
                            debug_clipped_primitives + 32'd1;
                        state <= ST_CLIP_START;
                    end
                end

                ST_CLIP_START: begin
                    clipper_start <= 1'b1;
                    state <= ST_CLIP_WAIT;
                end

                ST_CLIP_WAIT: begin
                    if (clipper_done) begin
                        if (clipper_error) begin
                            error <= 1'b1;
                            state <= ST_FINISH;
                        end else if (clipper_vertex_count < 4'd3) begin
                            state <= ST_NEXT_TRI;
                        end else begin
                            emitting_clipped <= 1'b1;
                            clipped_vertex_count <= clipper_vertex_count;
                            clipped_fan_index <= 4'd0;
                            clipped_triangles_remaining <=
                                clipper_vertex_count - 4'd2;
                            clipped_vertex_slot <= 2'd0;
                            state <= ST_CLIP_SELECT;
                        end
                    end
                end

                ST_CLIP_SELECT: begin
                    case (clipped_vertex_slot)
                        2'd0: clipper_read_index <= 4'd0;
                        2'd1: clipper_read_index <= clipped_fan_index + 4'd1;
                        default:
                            clipper_read_index <= clipped_fan_index + 4'd2;
                    endcase
                    state <= ST_CLIP_READ_WAIT;
                end

                ST_CLIP_READ_WAIT: begin
                    state <= ST_CLIP_VIEW_START;
                end

                ST_CLIP_VIEW_START: begin
                    clipped_x_q <= clipper_x;
                    clipped_y_q <= clipper_y;
                    clipped_z_q <= clipper_z;
                    clipped_w_q <= clipper_w;
                    clipped_u_q <= clipper_u;
                    clipped_v_q <= clipper_v;
                    clipped_color_q16_16 <= clipper_color_q16_16;
                    clipped_view_start <= 1'b1;
                    state <= ST_CLIP_VIEW_WAIT;
                end

                ST_CLIP_VIEW_WAIT: begin
                    if (clipped_view_done) begin
                        if (clipped_view_error) begin
                            error <= 1'b1;
                            state <= ST_FINISH;
                        end else begin
                            clipped_screen_x_q <= clipped_screen_x;
                            clipped_screen_y_q <= clipped_screen_y;
                            clipped_screen_z_q <= clipped_screen_z;
                            clipped_fraction_q <= {
                                clipped_varying_fraction_valid, clipped_inv_w_fraction,
                                clipped_v_over_w_fraction, clipped_u_over_w_fraction
                            };
                            clipped_inv_w_q <= clipped_inv_w;
                            clipped_u_over_w_q <= clipped_u_over_w;
                            clipped_v_over_w_q <= clipped_v_over_w;
                            clipped_packed_color_q <= clipped_color_bytes;
                            state <= ST_CLIP_RECORD_COMMIT;
                        end
                    end
                end

                ST_CLIP_RECORD_COMMIT: begin
                    case (clipped_vertex_slot)
                        2'd0: emit_vertex0 <= make_screen_record(
                            clipped_screen_x_q, clipped_screen_y_q,
                            clipped_screen_z_q, clipped_u_over_w_q,
                            clipped_v_over_w_q, clipped_inv_w_q,
                            clipped_packed_color_q, clipped_fraction_q);
                        2'd1: emit_vertex1 <= make_screen_record(
                            clipped_screen_x_q, clipped_screen_y_q,
                            clipped_screen_z_q, clipped_u_over_w_q,
                            clipped_v_over_w_q, clipped_inv_w_q,
                            clipped_packed_color_q, clipped_fraction_q);
                        default: emit_vertex2 <= make_screen_record(
                            clipped_screen_x_q, clipped_screen_y_q,
                            clipped_screen_z_q, clipped_u_over_w_q,
                            clipped_v_over_w_q, clipped_inv_w_q,
                            clipped_packed_color_q, clipped_fraction_q);
                    endcase
                    if (clipped_vertex_slot == 2'd2) begin
                        if (output_triangle_count >= MAX_OUTPUT_TRIANGLES) begin
                            error <= 1'b1;
                            state <= ST_FINISH;
                        end else begin
                            stream_kind <= 2'd0;
                            stream_data <= make_header(
                                triangle_color0,
                                draw_pipeline_state[22:0],
                                triangle_flags0[0],
                                triangle_flags0[15:4],
                                generated_triangle_count +
                                    draw_triangle_index);
                            stream_valid <= 1'b1;
                            state <= ST_EMIT_HEADER;
                        end
                    end else begin
                        clipped_vertex_slot <= clipped_vertex_slot + 2'd1;
                        state <= ST_CLIP_SELECT;
                    end
                end

                ST_EMIT_HEADER: begin
                    if (stream_handshake) begin
                        stream_kind <= 2'd1;
                        stream_data <= emit_vertex0;
                        state <= ST_EMIT_V0;
                    end
                end

                ST_EMIT_V0: begin
                    if (stream_handshake) begin
                        stream_kind <= 2'd2;
                        stream_data <= emit_vertex1;
                        state <= ST_EMIT_V1;
                    end
                end

                ST_EMIT_V1: begin
                    if (stream_handshake) begin
                        stream_kind <= 2'd3;
                        stream_data <= emit_vertex2;
                        state <= ST_EMIT_V2;
                    end
                end

                ST_EMIT_V2: begin
                    if (stream_handshake) begin
                        stream_valid <= 1'b0;
                        output_triangle_count <= output_triangle_count + 32'd1;
                        output_vertex_count <= output_vertex_count + 32'd3;
                        if (emitting_clipped &&
                            clipped_triangles_remaining > 4'd1) begin
                            clipped_fan_index <= clipped_fan_index + 4'd1;
                            clipped_triangles_remaining <=
                                clipped_triangles_remaining - 4'd1;
                            clipped_vertex_slot <= 2'd0;
                            state <= ST_CLIP_SELECT;
                        end else begin
                            emitting_clipped <= 1'b0;
                            state <= ST_NEXT_TRI;
                        end
                    end
                end

                ST_NEXT_TRI: begin
                    draw_triangle_index <= draw_triangle_index + 32'd1;
                    draw_triangles_remaining <=
                        draw_triangles_remaining - 32'd1;
                    assembled_i0 <= assembled_i0_advance;
                    assembled_i1 <= assembled_i1_advance;
                    assembled_i2 <= assembled_i2_advance;
                    if (draw_triangles_remaining > 32'd1) begin
                        state <= ST_TRI_PREP;
                    end else begin
                        state <= ST_NEXT_DRAW;
                    end
                end

                ST_NEXT_DRAW: begin
                    generated_triangle_count <= draw_generated_triangle_limit;
                    draws_remaining <= draws_remaining - 32'd1;
                    if (draws_remaining > 32'd1) begin
                        draw_index <= draw_index + 32'd1;
                        state <= ST_DRAW_ADDR_WAIT;
                    end else if (draw_generated_triangle_limit !=
                                 expected_triangle_count_q) begin
                        error <= 1'b1;
                        state <= ST_FINISH;
                    end else begin
                        state <= ST_FINISH;
                    end
                end

                ST_DRAW_ADDR_WAIT: begin
                    if (draw_record_addr_add_valid) begin
                        draw_record_addr <= draw_record_addr_add_value;
                        state <= ST_DRAW_AR;
                    end
                end

                ST_FINISH: begin
                    m_axi_arvalid <= 1'b0;
                    m_axi_rready <= 1'b0;
                    stream_valid <= 1'b0;
                    busy <= 1'b0;
                    done <= 1'b1;
                    state <= ST_IDLE;
                end

                default: begin
                    error <= 1'b1;
                    state <= ST_FINISH;
                end
            endcase
        end
    end

    // Saturation counters are observational. Capture their one-cycle events
    // locally before updating the lifetime counter so transform FIFO pointers
    // and clipper output selection never drive the counter's clock enable.
    always @(posedge clk) begin
        if (!resetn || (state == ST_IDLE && start)) begin
            debug_uv_event_count_q <= 2'd0;
        end else begin
            debug_uv_event_count_q <=
                {1'b0, transform_out_valid &&
                         state == ST_TRANSFORM_WAIT &&
                         transform_uv_saturation} +
                {1'b0, clipped_view_uv_saturation};
        end
    end

endmodule
