`timescale 1ns / 1ps

module mygpu_homogeneous_clipper (
    input wire clk,
    input wire resetn,
    input wire start,

    input wire signed [31:0] in_x0,
    input wire signed [31:0] in_y0,
    input wire signed [31:0] in_z0,
    input wire signed [31:0] in_w0,
    input wire signed [31:0] in_u0,
    input wire signed [31:0] in_v0,
    input wire [31:0] in_color0,
    input wire signed [31:0] in_x1,
    input wire signed [31:0] in_y1,
    input wire signed [31:0] in_z1,
    input wire signed [31:0] in_w1,
    input wire signed [31:0] in_u1,
    input wire signed [31:0] in_v1,
    input wire [31:0] in_color1,
    input wire signed [31:0] in_x2,
    input wire signed [31:0] in_y2,
    input wire signed [31:0] in_z2,
    input wire signed [31:0] in_w2,
    input wire signed [31:0] in_u2,
    input wire signed [31:0] in_v2,
    input wire [31:0] in_color2,

    input wire [3:0] read_index,
    output wire signed [31:0] out_x,
    output wire signed [31:0] out_y,
    output wire signed [31:0] out_z,
    output wire signed [31:0] out_w,
    output wire signed [31:0] out_u,
    output wire signed [31:0] out_v,
    output wire [31:0] out_color,
    output wire [127:0] out_color_q16_16,
    output reg [3:0] vertex_count,
    output reg busy,
    output reg done,
    output reg error,
    output reg distance_overflow_event,
    output reg attribute_overflow_event,
    output reg intersection_event
);

    localparam integer MAX_VERTICES = 9;
    localparam integer VERTEX_BITS = 320;

    localparam [4:0] ST_IDLE = 5'd0;
    localparam [4:0] ST_INIT_V1 = 5'd1;
    localparam [4:0] ST_INIT_V2 = 5'd2;
    localparam [4:0] ST_PLANE_INIT = 5'd3;
    localparam [4:0] ST_EDGE_FETCH = 5'd4;
    localparam [4:0] ST_EDGE = 5'd5;
    localparam [4:0] ST_DIV_START = 5'd6;
    localparam [4:0] ST_DIV_WAIT = 5'd7;
    localparam [4:0] ST_INTERP_START = 5'd8;
    localparam [4:0] ST_INTERP_WAIT = 5'd9;
    localparam [4:0] ST_APPEND_INTERSECTION = 5'd10;
    localparam [4:0] ST_APPEND_CURRENT = 5'd11;
    localparam [4:0] ST_EDGE_ADVANCE = 5'd12;
    localparam [4:0] ST_FINISH = 5'd13;
    localparam [4:0] ST_EDGE_CLASSIFY = 5'd14;
    localparam [4:0] ST_EDGE_CAPTURE = 5'd15;
    localparam [4:0] ST_EDGE_DISTANCE = 5'd16;
    localparam [4:0] ST_INTERP_COMMIT = 5'd17;

    reg [4:0] state;
    reg [2:0] plane_index;
    reg input_bank;
    reg final_bank;
    reg [3:0] input_count;
    reg [3:0] output_count;
    reg [3:0] current_index;
    reg [3:0] previous_index;

    reg [3:0] bank0_addr_a;
    reg [3:0] bank0_addr_b;
    reg bank0_we_a;
    reg bank0_we_b;
    reg [VERTEX_BITS-1:0] bank0_wdata_a;
    reg [VERTEX_BITS-1:0] bank0_wdata_b;
    wire [VERTEX_BITS-1:0] bank0_rdata_a;
    wire [VERTEX_BITS-1:0] bank0_rdata_b;
    reg [3:0] bank1_addr_a;
    reg [3:0] bank1_addr_b;
    reg bank1_we_a;
    reg bank1_we_b;
    reg [VERTEX_BITS-1:0] bank1_wdata_a;
    reg [VERTEX_BITS-1:0] bank1_wdata_b;
    wire [VERTEX_BITS-1:0] bank1_rdata_a;
    wire [VERTEX_BITS-1:0] bank1_rdata_b;

    wire [VERTEX_BITS-1:0] previous_vertex_memory = input_bank ?
        bank1_rdata_a : bank0_rdata_a;
    wire [VERTEX_BITS-1:0] current_vertex_memory = input_bank ?
        bank1_rdata_b : bank0_rdata_b;
    reg [VERTEX_BITS-1:0] previous_vertex;
    reg [VERTEX_BITS-1:0] current_vertex;
    wire [VERTEX_BITS-1:0] selected_output_vertex = final_bank ?
        bank1_rdata_a : bank0_rdata_a;

    wire signed [31:0] previous_x = previous_vertex[31:0];
    wire signed [31:0] previous_y = previous_vertex[63:32];
    wire signed [31:0] previous_z = previous_vertex[95:64];
    wire signed [31:0] previous_w = previous_vertex[127:96];
    wire signed [31:0] previous_u = previous_vertex[159:128];
    wire signed [31:0] previous_v = previous_vertex[191:160];
    wire signed [31:0] previous_a = previous_vertex[223:192];
    wire signed [31:0] previous_r = previous_vertex[255:224];
    wire signed [31:0] previous_g = previous_vertex[287:256];
    wire signed [31:0] previous_b = previous_vertex[319:288];
    wire signed [31:0] current_x = current_vertex[31:0];
    wire signed [31:0] current_y = current_vertex[63:32];
    wire signed [31:0] current_z = current_vertex[95:64];
    wire signed [31:0] current_w = current_vertex[127:96];
    wire signed [31:0] current_u = current_vertex[159:128];
    wire signed [31:0] current_v = current_vertex[191:160];
    wire signed [31:0] current_a = current_vertex[223:192];
    wire signed [31:0] current_r = current_vertex[255:224];
    wire signed [31:0] current_g = current_vertex[287:256];
    wire signed [31:0] current_b = current_vertex[319:288];

    function [VERTEX_BITS-1:0] make_vertex;
        input signed [31:0] x;
        input signed [31:0] y;
        input signed [31:0] z;
        input signed [31:0] w;
        input signed [31:0] u;
        input signed [31:0] v;
        input signed [31:0] a;
        input signed [31:0] r;
        input signed [31:0] g;
        input signed [31:0] b;
        begin
            make_vertex = {b, g, r, a, v, u, w, z, y, x};
        end
    endfunction

    wire [VERTEX_BITS-1:0] input_vertex0 = make_vertex(
        in_x0, in_y0, in_z0, in_w0, in_u0, in_v0,
        $signed({8'd0, in_color0[31:24], 16'd0}),
        $signed({8'd0, in_color0[23:16], 16'd0}),
        $signed({8'd0, in_color0[15:8], 16'd0}),
        $signed({8'd0, in_color0[7:0], 16'd0}));
    wire [VERTEX_BITS-1:0] input_vertex1 = make_vertex(
        in_x1, in_y1, in_z1, in_w1, in_u1, in_v1,
        $signed({8'd0, in_color1[31:24], 16'd0}),
        $signed({8'd0, in_color1[23:16], 16'd0}),
        $signed({8'd0, in_color1[15:8], 16'd0}),
        $signed({8'd0, in_color1[7:0], 16'd0}));
    wire [VERTEX_BITS-1:0] input_vertex2 = make_vertex(
        in_x2, in_y2, in_z2, in_w2, in_u2, in_v2,
        $signed({8'd0, in_color2[31:24], 16'd0}),
        $signed({8'd0, in_color2[23:16], 16'd0}),
        $signed({8'd0, in_color2[15:8], 16'd0}),
        $signed({8'd0, in_color2[7:0], 16'd0}));

    function signed [32:0] plane_distance_wide;
        input [2:0] plane;
        input signed [31:0] x;
        input signed [31:0] y;
        input signed [31:0] z;
        input signed [31:0] w;
        reg signed [32:0] x_ext;
        reg signed [32:0] y_ext;
        reg signed [32:0] z_ext;
        reg signed [32:0] w_ext;
        begin
            x_ext = {x[31], x};
            y_ext = {y[31], y};
            z_ext = {z[31], z};
            w_ext = {w[31], w};
            case (plane)
                3'd0: plane_distance_wide = w_ext + x_ext;
                3'd1: plane_distance_wide = w_ext - x_ext;
                3'd2: plane_distance_wide = w_ext + y_ext;
                3'd3: plane_distance_wide = w_ext - y_ext;
                3'd4: plane_distance_wide = w_ext + z_ext;
                default: plane_distance_wide = w_ext - z_ext;
            endcase
        end
    endfunction

    wire signed [32:0] previous_distance_wide = plane_distance_wide(
        plane_index, previous_x, previous_y, previous_z, previous_w);
    wire signed [32:0] current_distance_wide = plane_distance_wide(
        plane_index, current_x, current_y, current_z, current_w);
    reg signed [32:0] previous_distance_wide_q;
    reg signed [32:0] current_distance_wide_q;
    wire signed [33:0] distance_denominator_stage_wide =
        {previous_distance_wide_q[32], previous_distance_wide_q} -
        {current_distance_wide_q[32], current_distance_wide_q};
    wire previous_distance_stage_overflow =
        previous_distance_wide_q[32] != previous_distance_wide_q[31];
    wire current_distance_stage_overflow =
        current_distance_wide_q[32] != current_distance_wide_q[31];
    wire denominator_distance_stage_overflow =
        distance_denominator_stage_wide[33:31] !=
        {3{distance_denominator_stage_wide[31]}};
    reg signed [31:0] previous_distance_q;
    reg signed [31:0] current_distance_q;
    reg signed [31:0] distance_denominator_q;
    reg previous_inside_q;
    reg current_inside_q;
    reg distance_overflow_q;

    reg divider_start;
    wire divider_done;
    wire divider_error;
    wire signed [31:0] divider_quotient;
    reg signed [31:0] intersection_t;

    mygpu_signed_divider intersection_divider (
        .clk(clk),
        .resetn(resetn),
        .start(divider_start),
        .numerator_q16_16(previous_distance_q),
        .denominator_q16_16(distance_denominator_q),
        .busy(),
        .done(divider_done),
        .error(divider_error),
        .saturated(),
        .quotient_q16_16(divider_quotient)
    );

    reg [3:0] attribute_index;
    reg append_current_after_intersection;
    reg mul_valid;
    reg signed [31:0] mul_delta;
    wire mul_out_valid;
    wire [63:0] mul_product;
    wire signed [63:0] scaled_delta = $signed(mul_product) >>> 16;
    reg signed [31:0] intersection_x;
    reg signed [31:0] intersection_y;
    reg signed [31:0] intersection_z;
    reg signed [31:0] intersection_w;
    reg signed [31:0] intersection_u;
    reg signed [31:0] intersection_v;
    reg signed [31:0] intersection_a;
    reg signed [31:0] intersection_r;
    reg signed [31:0] intersection_g;
    reg signed [31:0] intersection_b;

    function signed [31:0] select_previous_attribute;
        input [3:0] index;
        begin
            case (index)
                4'd0: select_previous_attribute = previous_x;
                4'd1: select_previous_attribute = previous_y;
                4'd2: select_previous_attribute = previous_z;
                4'd3: select_previous_attribute = previous_w;
                4'd4: select_previous_attribute = previous_u;
                4'd5: select_previous_attribute = previous_v;
                4'd6: select_previous_attribute = previous_a;
                4'd7: select_previous_attribute = previous_r;
                4'd8: select_previous_attribute = previous_g;
                default: select_previous_attribute = previous_b;
            endcase
        end
    endfunction

    function signed [31:0] select_current_attribute;
        input [3:0] index;
        begin
            case (index)
                4'd0: select_current_attribute = current_x;
                4'd1: select_current_attribute = current_y;
                4'd2: select_current_attribute = current_z;
                4'd3: select_current_attribute = current_w;
                4'd4: select_current_attribute = current_u;
                4'd5: select_current_attribute = current_v;
                4'd6: select_current_attribute = current_a;
                4'd7: select_current_attribute = current_r;
                4'd8: select_current_attribute = current_g;
                default: select_current_attribute = current_b;
            endcase
        end
    endfunction

    wire signed [31:0] selected_previous_attribute =
        select_previous_attribute(attribute_index);
    wire signed [31:0] selected_current_attribute =
        select_current_attribute(attribute_index);
    wire signed [31:0] attribute_delta =
        selected_current_attribute - selected_previous_attribute;
    wire attribute_delta_overflow =
        (selected_current_attribute[31] !=
         selected_previous_attribute[31]) &&
        (attribute_delta[31] != selected_current_attribute[31]);
    reg attribute_delta_overflow_q;
    reg signed [63:0] interpolated_attribute_q;
    wire interpolated_add_valid;
    wire [63:0] interpolated_add_sum;
    mygpu_s64_add_pipeline interpolated_attribute_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(mul_out_valid),
        .in_a({{32{selected_previous_attribute[31]}},
               selected_previous_attribute}),
        .in_b(scaled_delta),
        .out_valid(interpolated_add_valid),
        .out_value(interpolated_add_sum)
    );
    wire signed [31:0] interpolated_attribute =
        interpolated_attribute_q[31:0];
    wire interpolated_attribute_overflow =
        interpolated_attribute_q[63:31] !=
        {33{interpolated_attribute_q[31]}};
    wire signed [31:0] snapped_intersection_x =
        plane_index == 3'd0 ? -intersection_w :
        (plane_index == 3'd1 ? intersection_w : intersection_x);
    wire signed [31:0] snapped_intersection_y =
        plane_index == 3'd2 ? -intersection_w :
        (plane_index == 3'd3 ? intersection_w : intersection_y);
    wire signed [31:0] snapped_intersection_z =
        plane_index == 3'd4 ? -intersection_w :
        (plane_index == 3'd5 ? intersection_w : intersection_z);
    wire [VERTEX_BITS-1:0] intersection_vertex = make_vertex(
        snapped_intersection_x, snapped_intersection_y,
        snapped_intersection_z, intersection_w,
        intersection_u, intersection_v, intersection_a,
        intersection_r, intersection_g, intersection_b);

    mygpu_dsp_mul_pipeline #(
        .A_WIDTH(32),
        .B_WIDTH(32),
        .SIGNED_MULTIPLY(1)
    ) intersection_multiplier (
        .clk(clk),
        .resetn(resetn),
        .in_valid(mul_valid),
        .in_a(mul_delta),
        .in_b(intersection_t),
        .out_valid(mul_out_valid),
        .out_product(mul_product)
    );

    function [7:0] color_channel;
        input signed [31:0] value;
        reg signed [31:0] rounded;
        begin
            rounded = value + 32'sd32768;
            if (rounded < 32'sd0)
                color_channel = 8'd0;
            else if (rounded > 32'sd16711680)
                color_channel = 8'hff;
            else
                color_channel = rounded[23:16];
        end
    endfunction

    wire [3:0] bounded_read_index = read_index < vertex_count ?
        read_index : 4'd0;
    assign out_x = selected_output_vertex[31:0];
    assign out_y = selected_output_vertex[63:32];
    assign out_z = selected_output_vertex[95:64];
    assign out_w = selected_output_vertex[127:96];
    assign out_u = selected_output_vertex[159:128];
    assign out_v = selected_output_vertex[191:160];
    wire signed [31:0] selected_a = selected_output_vertex[223:192];
    wire signed [31:0] selected_r = selected_output_vertex[255:224];
    wire signed [31:0] selected_g = selected_output_vertex[287:256];
    wire signed [31:0] selected_b = selected_output_vertex[319:288];
    assign out_color = {
        color_channel(selected_a), color_channel(selected_r),
        color_channel(selected_g), color_channel(selected_b)
    };
    assign out_color_q16_16 = selected_output_vertex[319:192];

    mygpu_clip_vertex_ram bank0 (
        .clk(clk),
        .addr_a(bank0_addr_a), .write_enable_a(bank0_we_a),
        .write_data_a(bank0_wdata_a), .read_data_a(bank0_rdata_a),
        .addr_b(bank0_addr_b), .write_enable_b(bank0_we_b),
        .write_data_b(bank0_wdata_b), .read_data_b(bank0_rdata_b)
    );

    mygpu_clip_vertex_ram bank1 (
        .clk(clk),
        .addr_a(bank1_addr_a), .write_enable_a(bank1_we_a),
        .write_data_a(bank1_wdata_a), .read_data_a(bank1_rdata_a),
        .addr_b(bank1_addr_b), .write_enable_b(bank1_we_b),
        .write_data_b(bank1_wdata_b), .read_data_b(bank1_rdata_b)
    );

    always @* begin
        bank0_addr_a = previous_index;
        bank0_addr_b = current_index;
        bank0_we_a = 1'b0;
        bank0_we_b = 1'b0;
        bank0_wdata_a = {VERTEX_BITS{1'b0}};
        bank0_wdata_b = {VERTEX_BITS{1'b0}};
        bank1_addr_a = previous_index;
        bank1_addr_b = current_index;
        bank1_we_a = 1'b0;
        bank1_we_b = 1'b0;
        bank1_wdata_a = {VERTEX_BITS{1'b0}};
        bank1_wdata_b = {VERTEX_BITS{1'b0}};

        if (!busy && !start) begin
            if (final_bank)
                bank1_addr_a = bounded_read_index;
            else
                bank0_addr_a = bounded_read_index;
        end

        case (state)
            ST_IDLE: begin
                if (start) begin
                    bank0_addr_a = 4'd0;
                    bank0_we_a = 1'b1;
                    bank0_wdata_a = input_vertex0;
                end
            end
            ST_INIT_V1: begin
                bank0_addr_a = 4'd1;
                bank0_we_a = 1'b1;
                bank0_wdata_a = input_vertex1;
            end
            ST_INIT_V2: begin
                bank0_addr_a = 4'd2;
                bank0_we_a = 1'b1;
                bank0_wdata_a = input_vertex2;
            end
            ST_EDGE: begin
                if (previous_inside_q == current_inside_q &&
                    current_inside_q &&
                    output_count < MAX_VERTICES) begin
                    if (input_bank) begin
                        bank0_addr_a = output_count;
                        bank0_we_a = 1'b1;
                        bank0_wdata_a = current_vertex;
                    end else begin
                        bank1_addr_a = output_count;
                        bank1_we_a = 1'b1;
                        bank1_wdata_a = current_vertex;
                    end
                end
            end
            ST_APPEND_INTERSECTION: begin
                if (input_bank) begin
                    bank0_addr_a = output_count;
                    bank0_we_a = 1'b1;
                    bank0_wdata_a = intersection_vertex;
                end else begin
                    bank1_addr_a = output_count;
                    bank1_we_a = 1'b1;
                    bank1_wdata_a = intersection_vertex;
                end
            end
            ST_APPEND_CURRENT: begin
                if (input_bank) begin
                    bank0_addr_a = output_count + 4'd1;
                    bank0_we_a = 1'b1;
                    bank0_wdata_a = current_vertex;
                end else begin
                    bank1_addr_a = output_count + 4'd1;
                    bank1_we_a = 1'b1;
                    bank1_wdata_a = current_vertex;
                end
            end
            default: begin
                bank0_we_a = 1'b0;
                bank1_we_a = 1'b0;
            end
        endcase
    end

    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            plane_index <= 3'd0;
            input_bank <= 1'b0;
            final_bank <= 1'b0;
            input_count <= 4'd0;
            output_count <= 4'd0;
            current_index <= 4'd0;
            previous_index <= 4'd0;
            previous_vertex <= {VERTEX_BITS{1'b0}};
            current_vertex <= {VERTEX_BITS{1'b0}};
            previous_distance_wide_q <= 33'sd0;
            current_distance_wide_q <= 33'sd0;
            previous_distance_q <= 32'sd0;
            current_distance_q <= 32'sd0;
            previous_inside_q <= 1'b0;
            current_inside_q <= 1'b0;
            distance_overflow_q <= 1'b0;
            divider_start <= 1'b0;
            intersection_t <= 32'sd0;
            attribute_index <= 4'd0;
            append_current_after_intersection <= 1'b0;
            mul_valid <= 1'b0;
            mul_delta <= 32'sd0;
            attribute_delta_overflow_q <= 1'b0;
            interpolated_attribute_q <= 64'sd0;
            intersection_x <= 32'sd0;
            intersection_y <= 32'sd0;
            intersection_z <= 32'sd0;
            intersection_w <= 32'sd0;
            intersection_u <= 32'sd0;
            intersection_v <= 32'sd0;
            intersection_a <= 32'sd0;
            intersection_r <= 32'sd0;
            intersection_g <= 32'sd0;
            intersection_b <= 32'sd0;
            vertex_count <= 4'd0;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            distance_overflow_event <= 1'b0;
            attribute_overflow_event <= 1'b0;
            intersection_event <= 1'b0;
        end else begin
            done <= 1'b0;
            divider_start <= 1'b0;
            mul_valid <= 1'b0;
            distance_overflow_event <= 1'b0;
            attribute_overflow_event <= 1'b0;
            intersection_event <= 1'b0;

            case (state)
                ST_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        input_bank <= 1'b0;
                        input_count <= 4'd3;
                        plane_index <= 3'd0;
                        vertex_count <= 4'd0;
                        error <= 1'b0;
                        attribute_delta_overflow_q <= 1'b0;
                        busy <= 1'b1;
                        state <= ST_INIT_V1;
                    end
                end

                ST_INIT_V1: begin
                    state <= ST_INIT_V2;
                end

                ST_INIT_V2: begin
                    state <= ST_PLANE_INIT;
                end

                ST_PLANE_INIT: begin
                    if (input_count == 4'd0) begin
                        final_bank <= input_bank;
                        vertex_count <= 4'd0;
                        state <= ST_FINISH;
                    end else begin
                        output_count <= 4'd0;
                        current_index <= 4'd0;
                        previous_index <= input_count - 4'd1;
                        state <= ST_EDGE_FETCH;
                    end
                end

                ST_EDGE_FETCH: begin
                    state <= ST_EDGE_CAPTURE;
                end

                ST_EDGE_CAPTURE: begin
                    previous_vertex <= previous_vertex_memory;
                    current_vertex <= current_vertex_memory;
                    state <= ST_EDGE_CLASSIFY;
                end

                ST_EDGE_CLASSIFY: begin
                    previous_distance_wide_q <= previous_distance_wide;
                    current_distance_wide_q <= current_distance_wide;
                    state <= ST_EDGE_DISTANCE;
                end

                ST_EDGE_DISTANCE: begin
                    previous_distance_q <= previous_distance_wide_q[31:0];
                    current_distance_q <= current_distance_wide_q[31:0];
                    distance_denominator_q <=
                        distance_denominator_stage_wide[31:0];
                    previous_inside_q <= !previous_distance_wide_q[31];
                    current_inside_q <= !current_distance_wide_q[31];
                    distance_overflow_q <=
                        previous_distance_stage_overflow ||
                        current_distance_stage_overflow ||
                        denominator_distance_stage_overflow;
                    state <= ST_EDGE;
                end

                ST_EDGE: begin
                    if (distance_overflow_q)
                        distance_overflow_event <= 1'b1;
                    if (previous_inside_q == current_inside_q) begin
                        if (current_inside_q) begin
                            if (output_count >= MAX_VERTICES) begin
                                error <= 1'b1;
                                state <= ST_FINISH;
                            end else begin
                                output_count <= output_count + 4'd1;
                                state <= ST_EDGE_ADVANCE;
                            end
                        end else begin
                            state <= ST_EDGE_ADVANCE;
                        end
                    end else begin
                        append_current_after_intersection <=
                            current_inside_q;
                        state <= ST_DIV_START;
                    end
                end

                ST_DIV_START: begin
                    divider_start <= 1'b1;
                    state <= ST_DIV_WAIT;
                end

                ST_DIV_WAIT: begin
                    if (divider_done) begin
                        if (divider_error) begin
                            error <= 1'b1;
                            state <= ST_FINISH;
                        end else begin
                            intersection_t <= divider_quotient < 32'sd0 ?
                                32'sd0 : (divider_quotient > 32'sd65536 ?
                                32'sd65536 : divider_quotient);
                            attribute_index <= 4'd0;
                            state <= ST_INTERP_START;
                        end
                    end
                end

                ST_INTERP_START: begin
                    mul_delta <= attribute_delta;
                    attribute_delta_overflow_q <=
                        attribute_delta_overflow;
                    mul_valid <= 1'b1;
                    state <= ST_INTERP_WAIT;
                end

                ST_INTERP_WAIT: begin
                    if (attribute_delta_overflow_q) begin
                        attribute_overflow_event <= 1'b1;
                        attribute_delta_overflow_q <= 1'b0;
                    end
                    if (interpolated_add_valid) begin
                        interpolated_attribute_q <= interpolated_add_sum;
                        state <= ST_INTERP_COMMIT;
                    end
                end

                ST_INTERP_COMMIT: begin
                    if (interpolated_attribute_overflow)
                        attribute_overflow_event <= 1'b1;
                    case (attribute_index)
                        4'd0: intersection_x <= interpolated_attribute;
                        4'd1: intersection_y <= interpolated_attribute;
                        4'd2: intersection_z <= interpolated_attribute;
                        4'd3: intersection_w <= interpolated_attribute;
                        4'd4: intersection_u <= interpolated_attribute;
                        4'd5: intersection_v <= interpolated_attribute;
                        4'd6: intersection_a <= interpolated_attribute;
                        4'd7: intersection_r <= interpolated_attribute;
                        4'd8: intersection_g <= interpolated_attribute;
                        default: intersection_b <= interpolated_attribute;
                    endcase
                    if (attribute_index == 4'd9) begin
                        state <= ST_APPEND_INTERSECTION;
                    end else begin
                        attribute_index <= attribute_index + 4'd1;
                        state <= ST_INTERP_START;
                    end
                end

                ST_APPEND_INTERSECTION: begin
                    intersection_event <= 1'b1;
                    if (output_count +
                        (append_current_after_intersection ? 4'd2 : 4'd1) >
                        MAX_VERTICES) begin
                        error <= 1'b1;
                        state <= ST_FINISH;
                    end else if (append_current_after_intersection) begin
                        state <= ST_APPEND_CURRENT;
                    end else begin
                        output_count <= output_count + 4'd1;
                        state <= ST_EDGE_ADVANCE;
                    end
                end

                ST_APPEND_CURRENT: begin
                    output_count <= output_count + 4'd2;
                    state <= ST_EDGE_ADVANCE;
                end

                ST_EDGE_ADVANCE: begin
                    if (current_index + 4'd1 >= input_count) begin
                        if (plane_index == 3'd5 || output_count == 4'd0) begin
                            final_bank <= !input_bank;
                            vertex_count <= output_count;
                            state <= ST_FINISH;
                        end else begin
                            input_bank <= !input_bank;
                            input_count <= output_count;
                            plane_index <= plane_index + 3'd1;
                            state <= ST_PLANE_INIT;
                        end
                    end else begin
                        previous_index <= current_index;
                        current_index <= current_index + 4'd1;
                        state <= ST_EDGE_FETCH;
                    end
                end

                ST_FINISH: begin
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

endmodule

module mygpu_clip_vertex_ram (
    input wire clk,
    input wire [3:0] addr_a,
    input wire write_enable_a,
    input wire [319:0] write_data_a,
    output reg [319:0] read_data_a,
    input wire [3:0] addr_b,
    input wire write_enable_b,
    input wire [319:0] write_data_b,
    output reg [319:0] read_data_b
);

    (* ram_style = "block" *) reg [319:0] memory [0:15];

    always @(posedge clk) begin
        if (write_enable_a)
            memory[addr_a] <= write_data_a;
        read_data_a <= memory[addr_a];
    end

    always @(posedge clk) begin
        if (write_enable_b)
            memory[addr_b] <= write_data_b;
        read_data_b <= memory[addr_b];
    end

endmodule
