`timescale 1ns / 1ps

// Fury-style texel address stage. A full 2x2 pixel quad remains intact through
// LOD selection, then the texture unit emits only its valid pixels here. Each
// token therefore carries one pixel and either one nearest address or four
// bilinear taps. Elastic stage boundaries allow the ordered cache backend to
// apply backpressure without a wide quad context-address array.
module mygpu_fury_texture_address_pipeline #(
    parameter integer ADDR_WIDTH = 32,
    parameter integer SLOT_WIDTH = 2
) (
    input wire clk,
    input wire resetn,
    input wire flush,
    input wire in_valid,
    output wire in_ready,
    input wire [SLOT_WIDTH-1:0] in_slot,
    input wire [1:0] in_pixel,
    input wire in_last,
    input wire [ADDR_WIDTH-1:0] in_base_addr,
    input wire [17:0] in_mip_tile_offset,
    input wire in_indexed,
    input wire [3:0] in_width_log2,
    input wire [3:0] in_height_log2,
    input wire [3:0] in_level,
    input wire [1:0] in_wrap_s,
    input wire [1:0] in_wrap_t,
    input wire in_linear,
    input wire signed [31:0] in_u,
    input wire signed [31:0] in_v,
    output wire out_valid,
    input wire out_ready,
    output wire [SLOT_WIDTH-1:0] out_slot,
    output wire [1:0] out_pixel,
    output wire out_last,
    output wire out_linear,
    output wire [7:0] out_frac_x,
    output wire [7:0] out_frac_y,
    output wire [ADDR_WIDTH*4-1:0] out_addr
);

    localparam integer INPUT_V_LSB = 0;
    localparam integer INPUT_U_LSB = INPUT_V_LSB + 32;
    localparam integer INPUT_LINEAR_LSB = INPUT_U_LSB + 32;
    localparam integer INPUT_WRAP_T_LSB = INPUT_LINEAR_LSB + 1;
    localparam integer INPUT_WRAP_S_LSB = INPUT_WRAP_T_LSB + 2;
    localparam integer INPUT_LEVEL_LSB = INPUT_WRAP_S_LSB + 2;
    localparam integer INPUT_HEIGHT_LOG2_LSB = INPUT_LEVEL_LSB + 4;
    localparam integer INPUT_WIDTH_LOG2_LSB = INPUT_HEIGHT_LOG2_LSB + 4;
    localparam integer INPUT_INDEXED_LSB = INPUT_WIDTH_LOG2_LSB + 4;
    localparam integer INPUT_MIP_OFFSET_LSB = INPUT_INDEXED_LSB + 1;
    localparam integer INPUT_BASE_LSB = INPUT_MIP_OFFSET_LSB + 18;
    localparam integer INPUT_LAST_LSB = INPUT_BASE_LSB + ADDR_WIDTH;
    localparam integer INPUT_PIXEL_LSB = INPUT_LAST_LSB + 1;
    localparam integer INPUT_SLOT_LSB = INPUT_PIXEL_LSB + 2;
    localparam integer INPUT_PAYLOAD_WIDTH = INPUT_SLOT_LSB + SLOT_WIDTH;
    wire address_pipeline_resetn = resetn && !flush;
    wire [INPUT_PAYLOAD_WIDTH-1:0] input_fifo_data = {
        in_slot, in_pixel, in_last, in_base_addr, in_mip_tile_offset,
        in_indexed, in_width_log2, in_height_log2, in_level,
        in_wrap_s, in_wrap_t, in_linear, in_u, in_v
    };
    wire [INPUT_PAYLOAD_WIDTH-1:0] input_pipe_data;
    wire input_pipe_valid;
    wire input_pipe_ready;
    wire input_fifo_ready;

    mygpu_elastic_fifo2 #(
        .WIDTH(INPUT_PAYLOAD_WIDTH),
        .PAYLOAD_CONTROL_REPLICAS(4)
    ) input_ready_slice (
        .clk(clk),
        .resetn(address_pipeline_resetn),
        .s_data(input_fifo_data),
        .s_valid(in_valid),
        .s_ready(input_fifo_ready),
        .m_data(input_pipe_data),
        .m_valid(input_pipe_valid),
        .m_ready(input_pipe_ready)
    );

    assign in_ready = input_fifo_ready;
    wire signed [31:0] input_pipe_v =
        input_pipe_data[INPUT_V_LSB +: 32];
    wire signed [31:0] input_pipe_u =
        input_pipe_data[INPUT_U_LSB +: 32];
    wire input_pipe_linear = input_pipe_data[INPUT_LINEAR_LSB];
    wire [1:0] input_pipe_wrap_t =
        input_pipe_data[INPUT_WRAP_T_LSB +: 2];
    wire [1:0] input_pipe_wrap_s =
        input_pipe_data[INPUT_WRAP_S_LSB +: 2];
    wire [3:0] input_pipe_level =
        input_pipe_data[INPUT_LEVEL_LSB +: 4];
    wire [3:0] input_pipe_height_log2 =
        input_pipe_data[INPUT_HEIGHT_LOG2_LSB +: 4];
    wire [3:0] input_pipe_width_log2 =
        input_pipe_data[INPUT_WIDTH_LOG2_LSB +: 4];
    wire input_pipe_indexed = input_pipe_data[INPUT_INDEXED_LSB];
    wire [17:0] input_pipe_mip_offset =
        input_pipe_data[INPUT_MIP_OFFSET_LSB +: 18];
    wire [ADDR_WIDTH-1:0] input_pipe_base =
        input_pipe_data[INPUT_BASE_LSB +: ADDR_WIDTH];
    wire input_pipe_last = input_pipe_data[INPUT_LAST_LSB];
    wire [1:0] input_pipe_pixel =
        input_pipe_data[INPUT_PIXEL_LSB +: 2];
    wire [SLOT_WIDTH-1:0] input_pipe_slot =
        input_pipe_data[INPUT_SLOT_LSB +: SLOT_WIDTH];

    reg stage0_valid;
    reg [SLOT_WIDTH-1:0] stage0_slot;
    reg [1:0] stage0_pixel;
    reg stage0_last;
    localparam integer BASE_HIGH_WIDTH = ADDR_WIDTH - 16;
    reg [15:0] stage0_mip_base_low;
    reg [BASE_HIGH_WIDTH-1:0] stage0_mip_base_high;
    reg [BASE_HIGH_WIDTH-1:0] stage0_mip_offset_high;
    reg stage0_mip_base_carry;
    reg stage0_indexed;
    reg stage0_linear;
    reg [1:0] stage0_wrap_s;
    reg [1:0] stage0_wrap_t;
    reg [3:0] stage0_width_log2;
    reg [3:0] stage0_height_log2;
    reg [15:0] stage0_u;
    reg [15:0] stage0_v;

    reg scale_low_valid;
    reg [SLOT_WIDTH-1:0] scale_low_slot;
    reg [1:0] scale_low_pixel;
    reg scale_low_last;
    reg [ADDR_WIDTH-1:0] scale_low_mip_base;
    reg scale_low_indexed;
    reg scale_low_linear;
    reg [1:0] scale_low_wrap_s;
    reg [1:0] scale_low_wrap_t;
    reg [3:0] scale_low_width_log2;
    reg [3:0] scale_low_height_log2;
    reg [26:0] scale_low_u;
    reg [26:0] scale_low_v;

    reg stage1_valid;
    reg [SLOT_WIDTH-1:0] stage1_slot;
    reg [1:0] stage1_pixel;
    reg stage1_last;
    reg [ADDR_WIDTH-1:0] stage1_mip_base;
    reg stage1_indexed;
    reg stage1_linear;
    reg [1:0] stage1_wrap_s;
    reg [1:0] stage1_wrap_t;
    reg [3:0] stage1_width_log2;
    reg [3:0] stage1_height_log2;
    reg [10:0] stage1_x;
    reg [10:0] stage1_y;
    reg [7:0] stage1_frac_x;
    reg [7:0] stage1_frac_y;

    reg stage2_valid;
    reg [SLOT_WIDTH-1:0] stage2_slot;
    reg [1:0] stage2_pixel;
    reg stage2_last;
    reg [ADDR_WIDTH-1:0] stage2_mip_base;
    reg stage2_indexed;
    reg stage2_linear;
    reg [3:0] stage2_width_log2;
    reg [10:0] stage2_x0;
    reg [10:0] stage2_x1;
    reg [10:0] stage2_y0;
    reg [10:0] stage2_y1;
    reg [7:0] stage2_frac_x;
    reg [7:0] stage2_frac_y;

    localparam integer STAGE2_FRAC_Y_LSB = 0;
    localparam integer STAGE2_FRAC_X_LSB = 8;
    localparam integer STAGE2_Y1_LSB = 16;
    localparam integer STAGE2_Y0_LSB = 27;
    localparam integer STAGE2_X1_LSB = 38;
    localparam integer STAGE2_X0_LSB = 49;
    localparam integer STAGE2_WIDTH_LOG2_LSB = 60;
    localparam integer STAGE2_LINEAR_LSB = 64;
    localparam integer STAGE2_INDEXED_LSB = 65;
    localparam integer STAGE2_MIP_BASE_LSB = 66;
    localparam integer STAGE2_LAST_LSB =
        STAGE2_MIP_BASE_LSB + ADDR_WIDTH;
    localparam integer STAGE2_PIXEL_LSB = STAGE2_LAST_LSB + 1;
    localparam integer STAGE2_SLOT_LSB = STAGE2_PIXEL_LSB + 2;
    localparam integer STAGE2_PAYLOAD_WIDTH =
        STAGE2_SLOT_LSB + SLOT_WIDTH;

    wire [STAGE2_PAYLOAD_WIDTH-1:0] stage2_fifo_input = {
        stage2_slot,
        stage2_pixel,
        stage2_last,
        stage2_mip_base,
        stage2_indexed,
        stage2_linear,
        stage2_width_log2,
        stage2_x0,
        stage2_x1,
        stage2_y0,
        stage2_y1,
        stage2_frac_x,
        stage2_frac_y
    };
    wire [STAGE2_PAYLOAD_WIDTH-1:0] stage2_fifo_output;
    wire stage2_fifo_input_ready;
    wire stage2_fifo_input_ready_replica;
    wire stage2_fifo_output_valid;
    wire stage2_fifo_output_ready;
    mygpu_elastic_fifo2 #(
        .WIDTH(STAGE2_PAYLOAD_WIDTH),
        .READY_REPLICA(1)
    ) stage2_ready_slice (
        .clk(clk),
        .resetn(address_pipeline_resetn),
        .s_data(stage2_fifo_input),
        .s_valid(stage2_valid),
        .s_ready(stage2_fifo_input_ready),
        .s_ready_replica(stage2_fifo_input_ready_replica),
        .m_data(stage2_fifo_output),
        .m_valid(stage2_fifo_output_valid),
        .m_ready(stage2_fifo_output_ready)
    );

    wire [7:0] stage2_pipe_frac_y =
        stage2_fifo_output[STAGE2_FRAC_Y_LSB +: 8];
    wire [7:0] stage2_pipe_frac_x =
        stage2_fifo_output[STAGE2_FRAC_X_LSB +: 8];
    wire [10:0] stage2_pipe_y1 =
        stage2_fifo_output[STAGE2_Y1_LSB +: 11];
    wire [10:0] stage2_pipe_y0 =
        stage2_fifo_output[STAGE2_Y0_LSB +: 11];
    wire [10:0] stage2_pipe_x1 =
        stage2_fifo_output[STAGE2_X1_LSB +: 11];
    wire [10:0] stage2_pipe_x0 =
        stage2_fifo_output[STAGE2_X0_LSB +: 11];
    wire [3:0] stage2_pipe_width_log2 =
        stage2_fifo_output[STAGE2_WIDTH_LOG2_LSB +: 4];
    wire stage2_pipe_linear = stage2_fifo_output[STAGE2_LINEAR_LSB];
    wire stage2_pipe_indexed = stage2_fifo_output[STAGE2_INDEXED_LSB];
    wire [ADDR_WIDTH-1:0] stage2_pipe_mip_base =
        stage2_fifo_output[STAGE2_MIP_BASE_LSB +: ADDR_WIDTH];
    wire stage2_pipe_last = stage2_fifo_output[STAGE2_LAST_LSB];
    wire [1:0] stage2_pipe_pixel =
        stage2_fifo_output[STAGE2_PIXEL_LSB +: 2];
    wire [SLOT_WIDTH-1:0] stage2_pipe_slot =
        stage2_fifo_output[STAGE2_SLOT_LSB +: SLOT_WIDTH];

    reg row_low_valid;
    reg [SLOT_WIDTH-1:0] row_low_slot;
    reg [1:0] row_low_pixel;
    reg row_low_last;
    reg [ADDR_WIDTH-1:0] row_low_mip_base;
    reg row_low_indexed;
    reg row_low_linear;
    reg [17:0] row_low_row0;
    reg [17:0] row_low_row1;
    reg [1:0] row_low_shift_high;
    reg [8:0] row_low_col0;
    reg [8:0] row_low_col1;
    reg [1:0] row_low_x0_low;
    reg [1:0] row_low_x1_low;
    reg [1:0] row_low_y0_low;
    reg [1:0] row_low_y1_low;
    reg [7:0] row_low_frac_x;
    reg [7:0] row_low_frac_y;

    reg stage3_valid;
    reg [SLOT_WIDTH-1:0] stage3_slot;
    reg [1:0] stage3_pixel;
    reg stage3_last;
    reg [ADDR_WIDTH-1:0] stage3_mip_base;
    reg stage3_indexed;
    reg stage3_linear;
    reg [17:0] stage3_row0;
    reg [17:0] stage3_row1;
    reg [8:0] stage3_col0;
    reg [8:0] stage3_col1;
    reg [1:0] stage3_x0_low;
    reg [1:0] stage3_x1_low;
    reg [1:0] stage3_y0_low;
    reg [1:0] stage3_y1_low;
    reg [7:0] stage3_frac_x;
    reg [7:0] stage3_frac_y;

    localparam integer STAGE3_FRAC_Y_LSB = 0;
    localparam integer STAGE3_FRAC_X_LSB = 8;
    localparam integer STAGE3_Y1_LOW_LSB = 16;
    localparam integer STAGE3_Y0_LOW_LSB = 18;
    localparam integer STAGE3_X1_LOW_LSB = 20;
    localparam integer STAGE3_X0_LOW_LSB = 22;
    localparam integer STAGE3_COL1_LSB = 24;
    localparam integer STAGE3_COL0_LSB = 33;
    localparam integer STAGE3_ROW1_LSB = 42;
    localparam integer STAGE3_ROW0_LSB = 60;
    localparam integer STAGE3_INDEXED_LSB = 78;
    localparam integer STAGE3_MIP_BASE_LSB = 79;
    localparam integer STAGE3_LINEAR_LSB =
        STAGE3_MIP_BASE_LSB + ADDR_WIDTH;
    localparam integer STAGE3_LAST_LSB = STAGE3_LINEAR_LSB + 1;
    localparam integer STAGE3_PIXEL_LSB = STAGE3_LAST_LSB + 1;
    localparam integer STAGE3_SLOT_LSB = STAGE3_PIXEL_LSB + 2;
    localparam integer STAGE3_PAYLOAD_WIDTH =
        STAGE3_SLOT_LSB + SLOT_WIDTH;

    wire [STAGE3_PAYLOAD_WIDTH-1:0] stage3_fifo_input = {
        stage3_slot,
        stage3_pixel,
        stage3_last,
        stage3_linear,
        stage3_mip_base,
        stage3_indexed,
        stage3_row0,
        stage3_row1,
        stage3_col0,
        stage3_col1,
        stage3_x0_low,
        stage3_x1_low,
        stage3_y0_low,
        stage3_y1_low,
        stage3_frac_x,
        stage3_frac_y
    };
    wire [STAGE3_PAYLOAD_WIDTH-1:0] stage3_fifo_output;
    wire stage3_fifo_input_ready;
    wire stage3_fifo_output_valid;
    wire stage3_fifo_output_ready;

    mygpu_elastic_fifo2 #(
        .WIDTH(STAGE3_PAYLOAD_WIDTH)
    ) stage3_ready_slice (
        .clk(clk),
        .resetn(address_pipeline_resetn),
        .s_data(stage3_fifo_input),
        .s_valid(stage3_valid),
        .s_ready(stage3_fifo_input_ready),
        .m_data(stage3_fifo_output),
        .m_valid(stage3_fifo_output_valid),
        .m_ready(stage3_fifo_output_ready)
    );

    wire [7:0] stage3_pipe_frac_y =
        stage3_fifo_output[STAGE3_FRAC_Y_LSB +: 8];
    wire [7:0] stage3_pipe_frac_x =
        stage3_fifo_output[STAGE3_FRAC_X_LSB +: 8];
    wire [1:0] stage3_pipe_y1_low =
        stage3_fifo_output[STAGE3_Y1_LOW_LSB +: 2];
    wire [1:0] stage3_pipe_y0_low =
        stage3_fifo_output[STAGE3_Y0_LOW_LSB +: 2];
    wire [1:0] stage3_pipe_x1_low =
        stage3_fifo_output[STAGE3_X1_LOW_LSB +: 2];
    wire [1:0] stage3_pipe_x0_low =
        stage3_fifo_output[STAGE3_X0_LOW_LSB +: 2];
    wire [8:0] stage3_pipe_col1 =
        stage3_fifo_output[STAGE3_COL1_LSB +: 9];
    wire [8:0] stage3_pipe_col0 =
        stage3_fifo_output[STAGE3_COL0_LSB +: 9];
    wire [17:0] stage3_pipe_row1 =
        stage3_fifo_output[STAGE3_ROW1_LSB +: 18];
    wire [17:0] stage3_pipe_row0 =
        stage3_fifo_output[STAGE3_ROW0_LSB +: 18];
    wire stage3_pipe_indexed =
        stage3_fifo_output[STAGE3_INDEXED_LSB];
    wire [ADDR_WIDTH-1:0] stage3_pipe_mip_base =
        stage3_fifo_output[STAGE3_MIP_BASE_LSB +: ADDR_WIDTH];
    wire stage3_pipe_linear = stage3_fifo_output[STAGE3_LINEAR_LSB];
    wire stage3_pipe_last = stage3_fifo_output[STAGE3_LAST_LSB];
    wire [1:0] stage3_pipe_pixel =
        stage3_fifo_output[STAGE3_PIXEL_LSB +: 2];
    wire [SLOT_WIDTH-1:0] stage3_pipe_slot =
        stage3_fifo_output[STAGE3_SLOT_LSB +: SLOT_WIDTH];

    reg stage4_valid;
    reg [SLOT_WIDTH-1:0] stage4_slot;
    reg [1:0] stage4_pixel;
    reg stage4_last;
    reg stage4_linear;
    reg [7:0] stage4_frac_x;
    reg [7:0] stage4_frac_y;
    reg [BASE_HIGH_WIDTH-1:0] stage4_mip_base_high;
    reg [BASE_HIGH_WIDTH-1:0] stage4_offset_high0;
    reg [BASE_HIGH_WIDTH-1:0] stage4_offset_high1;
    reg [BASE_HIGH_WIDTH-1:0] stage4_offset_high2;
    reg [BASE_HIGH_WIDTH-1:0] stage4_offset_high3;
    reg [15:0] stage4_addr_low0;
    reg [15:0] stage4_addr_low1;
    reg [15:0] stage4_addr_low2;
    reg [15:0] stage4_addr_low3;
    reg stage4_addr_carry0;
    reg stage4_addr_carry1;
    reg stage4_addr_carry2;
    reg stage4_addr_carry3;

    reg stage5_valid;
    reg [SLOT_WIDTH-1:0] stage5_slot;
    reg [1:0] stage5_pixel;
    reg stage5_last;
    reg stage5_linear;
    reg [7:0] stage5_frac_x;
    reg [7:0] stage5_frac_y;
    reg [ADDR_WIDTH-1:0] stage5_addr0;
    reg [ADDR_WIDTH-1:0] stage5_addr1;
    reg [ADDR_WIDTH-1:0] stage5_addr2;
    reg [ADDR_WIDTH-1:0] stage5_addr3;

    wire stage5_ready = !stage5_valid || out_ready;
    wire stage4_ready = !stage4_valid || stage5_ready;
    assign stage3_fifo_output_ready = stage4_ready;
    wire stage3_ready = !stage3_valid || stage3_fifo_input_ready;
    wire row_low_ready = !row_low_valid || stage3_ready;
    assign stage2_fifo_output_ready = row_low_ready;
    // The original READY remains the FIFO handshake.  Its cycle-identical
    // replica is placed beside the upstream payload registers, avoiding one
    // high-fanout ready net across the complete address pipeline.
    wire stage2_ready = !stage2_valid ||
        stage2_fifo_input_ready_replica;
    wire stage1_ready = !stage1_valid || stage2_ready;
    wire scale_low_ready = !scale_low_valid || stage1_ready;
    wire stage0_ready = !stage0_valid || scale_low_ready;
    assign input_pipe_ready = stage0_ready;

    assign out_valid = stage5_valid;
    assign out_slot = stage5_slot;
    assign out_pixel = stage5_pixel;
    assign out_last = stage5_last;
    assign out_linear = stage5_linear;
    assign out_frac_x = stage5_frac_x;
    assign out_frac_y = stage5_frac_y;
    assign out_addr = {
        stage5_addr3, stage5_addr2, stage5_addr1, stage5_addr0
    };

    function [15:0] normalize_q15;
        input signed [31:0] value;
        input [1:0] wrap_mode;
        begin
            if (wrap_mode == 2'd0)
                normalize_q15 = {1'b0, value[14:0]};
            else if (value[31])
                normalize_q15 = 16'd0;
            else if (|value[30:15])
                normalize_q15 = 16'd32767;
            else
                normalize_q15 = value[15:0];
        end
    endfunction

    function [3:0] mip_dimension_log2;
        input [3:0] base_log2;
        input [3:0] level;
        begin
            mip_dimension_log2 = base_log2 > level ?
                base_log2 - level : 4'd0;
        end
    endfunction

    function [10:0] neighbor_coordinate;
        input [10:0] coordinate;
        input [3:0] dimension_log2;
        input [1:0] wrap_mode;
        reg [11:0] dimension;
        reg [10:0] last_coordinate;
        begin
            dimension = 12'd1 << dimension_log2;
            last_coordinate = dimension[10:0] - 1'b1;
            if (coordinate != last_coordinate)
                neighbor_coordinate = coordinate + 1'b1;
            else if (wrap_mode == 2'd0)
                neighbor_coordinate = 11'd0;
            else
                neighbor_coordinate = last_coordinate;
        end
    endfunction

    function [10:0] previous_coordinate;
        input [10:0] coordinate;
        input [3:0] dimension_log2;
        input [1:0] wrap_mode;
        reg [11:0] dimension;
        begin
            dimension = 12'd1 << dimension_log2;
            if (coordinate != 11'd0)
                previous_coordinate = coordinate - 1'b1;
            else if (wrap_mode == 2'd0)
                previous_coordinate = dimension[10:0] - 1'b1;
            else
                previous_coordinate = 11'd0;
        end
    endfunction

    function [ADDR_WIDTH-1:0] tiled_offset;
        input [17:0] row;
        input [8:0] column;
        input [1:0] y_low;
        input [1:0] x_low;
        input indexed;
        reg [17:0] tile_index;
        begin
            tile_index = row | {{9{1'b0}}, column};
            if (indexed)
                tiled_offset =
                    {{(ADDR_WIDTH-22){1'b0}}, tile_index, 4'b0000} |
                    {{(ADDR_WIDTH-4){1'b0}}, y_low, x_low};
            else
                tiled_offset =
                    {{(ADDR_WIDTH-24){1'b0}}, tile_index, 6'b000000} |
                    {{(ADDR_WIDTH-6){1'b0}}, y_low, x_low, 2'b00};
        end
    endfunction

    wire [ADDR_WIDTH-1:0] input_mip_offset_bytes =
        {{(ADDR_WIDTH-18){1'b0}}, input_pipe_mip_offset} <<
        (input_pipe_indexed ? 5'd4 : 5'd6);
    wire [16:0] input_mip_base_low_sum =
        {1'b0, input_pipe_base[15:0]} +
        {1'b0, input_mip_offset_bytes[15:0]};
    wire [BASE_HIGH_WIDTH:0] stage0_mip_base_high_sum =
        {1'b0, stage0_mip_base_high} +
        {1'b0, stage0_mip_offset_high} + stage0_mip_base_carry;

    wire [26:0] scale_high_u =
        scale_low_u << {scale_low_width_log2[3:2], 2'b00};
    wire [26:0] scale_high_v =
        scale_low_v << {scale_low_height_log2[3:2], 2'b00};

    // Linear filtering samples around texel centers: t = u * size - 1/2.
    // Keep the existing scale stage, then subtract the half texel by moving
    // the first tap back when the original fraction is below 1/2. Toggling
    // fraction bit 7 supplies frac(t) without a wide subtract after scaling.
    // Apply wrap/clamp to each tap independently: at a clamped left edge
    // both taps must be zero, while repeat pairs the last and first texels.
    wire stage1_previous_x = stage1_linear && !stage1_frac_x[7];
    wire stage1_previous_y = stage1_linear && !stage1_frac_y[7];

    wire [3:0] stage2_row_shift = stage2_pipe_width_log2 > 4'd2 ?
        stage2_pipe_width_log2 - 4'd2 : 4'd0;
    wire [17:0] stage2_row0_low =
        {{9{1'b0}}, stage2_pipe_y0[10:2]} << stage2_row_shift[1:0];
    wire [17:0] stage2_row1_low =
        {{9{1'b0}}, stage2_pipe_y1[10:2]} << stage2_row_shift[1:0];

    wire [ADDR_WIDTH-1:0] stage3_offset0 = tiled_offset(
        stage3_pipe_row0, stage3_pipe_col0,
        stage3_pipe_y0_low, stage3_pipe_x0_low, stage3_pipe_indexed);
    wire [ADDR_WIDTH-1:0] stage3_offset1 = tiled_offset(
        stage3_pipe_row0, stage3_pipe_col1,
        stage3_pipe_y0_low, stage3_pipe_x1_low, stage3_pipe_indexed);
    wire [ADDR_WIDTH-1:0] stage3_offset2 = tiled_offset(
        stage3_pipe_row1, stage3_pipe_col0,
        stage3_pipe_y1_low, stage3_pipe_x0_low, stage3_pipe_indexed);
    wire [ADDR_WIDTH-1:0] stage3_offset3 = tiled_offset(
        stage3_pipe_row1, stage3_pipe_col1,
        stage3_pipe_y1_low, stage3_pipe_x1_low, stage3_pipe_indexed);
    wire [16:0] stage3_addr_low_sum0 =
        {1'b0, stage3_pipe_mip_base[15:0]} +
        {1'b0, stage3_offset0[15:0]};
    wire [16:0] stage3_addr_low_sum1 =
        {1'b0, stage3_pipe_mip_base[15:0]} +
        {1'b0, stage3_offset1[15:0]};
    wire [16:0] stage3_addr_low_sum2 =
        {1'b0, stage3_pipe_mip_base[15:0]} +
        {1'b0, stage3_offset2[15:0]};
    wire [16:0] stage3_addr_low_sum3 =
        {1'b0, stage3_pipe_mip_base[15:0]} +
        {1'b0, stage3_offset3[15:0]};

    wire [BASE_HIGH_WIDTH:0] stage4_addr_high_sum0 =
        {1'b0, stage4_mip_base_high} +
        {1'b0, stage4_offset_high0} + stage4_addr_carry0;
    wire [BASE_HIGH_WIDTH:0] stage4_addr_high_sum1 =
        {1'b0, stage4_mip_base_high} +
        {1'b0, stage4_offset_high1} + stage4_addr_carry1;
    wire [BASE_HIGH_WIDTH:0] stage4_addr_high_sum2 =
        {1'b0, stage4_mip_base_high} +
        {1'b0, stage4_offset_high2} + stage4_addr_carry2;
    wire [BASE_HIGH_WIDTH:0] stage4_addr_high_sum3 =
        {1'b0, stage4_mip_base_high} +
        {1'b0, stage4_offset_high3} + stage4_addr_carry3;

    // Payload registers intentionally have no reset. Valid tokens are their
    // sole visibility guard, keeping reset off this 480 MHz datapath.
    always @(posedge clk) begin
        if (stage0_ready) begin
            stage0_slot <= input_pipe_slot;
            stage0_pixel <= input_pipe_pixel;
            stage0_last <= input_pipe_last;
            stage0_mip_base_low <= input_mip_base_low_sum[15:0];
            stage0_mip_base_high <= input_pipe_base[ADDR_WIDTH-1:16];
            stage0_mip_offset_high <=
                input_mip_offset_bytes[ADDR_WIDTH-1:16];
            stage0_mip_base_carry <= input_mip_base_low_sum[16];
            stage0_indexed <= input_pipe_indexed;
            stage0_linear <= input_pipe_linear;
            stage0_wrap_s <= input_pipe_wrap_s;
            stage0_wrap_t <= input_pipe_wrap_t;
            stage0_width_log2 <= mip_dimension_log2(
                input_pipe_width_log2, input_pipe_level);
            stage0_height_log2 <= mip_dimension_log2(
                input_pipe_height_log2, input_pipe_level);
            stage0_u <= normalize_q15(input_pipe_u, input_pipe_wrap_s);
            stage0_v <= normalize_q15(input_pipe_v, input_pipe_wrap_t);
        end

        if (scale_low_ready) begin
            scale_low_slot <= stage0_slot;
            scale_low_pixel <= stage0_pixel;
            scale_low_last <= stage0_last;
            scale_low_mip_base <= {
                stage0_mip_base_high_sum[BASE_HIGH_WIDTH-1:0],
                stage0_mip_base_low
            };
            scale_low_indexed <= stage0_indexed;
            scale_low_linear <= stage0_linear;
            scale_low_wrap_s <= stage0_wrap_s;
            scale_low_wrap_t <= stage0_wrap_t;
            scale_low_width_log2 <= stage0_width_log2;
            scale_low_height_log2 <= stage0_height_log2;
            scale_low_u <= {11'd0, stage0_u} <<
                stage0_width_log2[1:0];
            scale_low_v <= {11'd0, stage0_v} <<
                stage0_height_log2[1:0];
        end

        if (stage1_ready) begin
            stage1_slot <= scale_low_slot;
            stage1_pixel <= scale_low_pixel;
            stage1_last <= scale_low_last;
            stage1_mip_base <= scale_low_mip_base;
            stage1_indexed <= scale_low_indexed;
            stage1_linear <= scale_low_linear;
            stage1_wrap_s <= scale_low_wrap_s;
            stage1_wrap_t <= scale_low_wrap_t;
            stage1_width_log2 <= scale_low_width_log2;
            stage1_height_log2 <= scale_low_height_log2;
            stage1_x <= scale_high_u[25:15];
            stage1_y <= scale_high_v[25:15];
            stage1_frac_x <= scale_high_u[14:7];
            stage1_frac_y <= scale_high_v[14:7];
        end

        if (stage2_ready) begin
            stage2_slot <= stage1_slot;
            stage2_pixel <= stage1_pixel;
            stage2_last <= stage1_last;
            stage2_mip_base <= stage1_mip_base;
            stage2_indexed <= stage1_indexed;
            stage2_linear <= stage1_linear;
            stage2_width_log2 <= stage1_width_log2;
            stage2_x0 <= stage1_previous_x ? previous_coordinate(
                stage1_x, stage1_width_log2, stage1_wrap_s) : stage1_x;
            stage2_x1 <= stage1_previous_x ? stage1_x : neighbor_coordinate(
                stage1_x, stage1_width_log2, stage1_wrap_s);
            stage2_y0 <= stage1_previous_y ? previous_coordinate(
                stage1_y, stage1_height_log2, stage1_wrap_t) : stage1_y;
            stage2_y1 <= stage1_previous_y ? stage1_y : neighbor_coordinate(
                stage1_y, stage1_height_log2, stage1_wrap_t);
            stage2_frac_x <= stage1_frac_x ^ {stage1_linear, 7'b0};
            stage2_frac_y <= stage1_frac_y ^ {stage1_linear, 7'b0};
        end

        if (row_low_ready) begin
            row_low_slot <= stage2_pipe_slot;
            row_low_pixel <= stage2_pipe_pixel;
            row_low_last <= stage2_pipe_last;
            row_low_mip_base <= stage2_pipe_mip_base;
            row_low_indexed <= stage2_pipe_indexed;
            row_low_linear <= stage2_pipe_linear;
            row_low_row0 <= stage2_row0_low;
            row_low_row1 <= stage2_row1_low;
            row_low_shift_high <= stage2_row_shift[3:2];
            row_low_col0 <= stage2_pipe_x0[10:2];
            row_low_col1 <= stage2_pipe_x1[10:2];
            row_low_x0_low <= stage2_pipe_x0[1:0];
            row_low_x1_low <= stage2_pipe_x1[1:0];
            row_low_y0_low <= stage2_pipe_y0[1:0];
            row_low_y1_low <= stage2_pipe_y1[1:0];
            row_low_frac_x <= stage2_pipe_frac_x;
            row_low_frac_y <= stage2_pipe_frac_y;
        end

        if (stage3_ready) begin
            stage3_slot <= row_low_slot;
            stage3_pixel <= row_low_pixel;
            stage3_last <= row_low_last;
            stage3_mip_base <= row_low_mip_base;
            stage3_indexed <= row_low_indexed;
            stage3_linear <= row_low_linear;
            stage3_row0 <= row_low_row0 <<
                {row_low_shift_high, 2'b00};
            stage3_row1 <= row_low_row1 <<
                {row_low_shift_high, 2'b00};
            stage3_col0 <= row_low_col0;
            stage3_col1 <= row_low_col1;
            stage3_x0_low <= row_low_x0_low;
            stage3_x1_low <= row_low_x1_low;
            stage3_y0_low <= row_low_y0_low;
            stage3_y1_low <= row_low_y1_low;
            stage3_frac_x <= row_low_frac_x;
            stage3_frac_y <= row_low_frac_y;
        end

        if (stage4_ready) begin
            stage4_slot <= stage3_pipe_slot;
            stage4_pixel <= stage3_pipe_pixel;
            stage4_last <= stage3_pipe_last;
            stage4_linear <= stage3_pipe_linear;
            stage4_frac_x <= stage3_pipe_frac_x;
            stage4_frac_y <= stage3_pipe_frac_y;
            stage4_mip_base_high <=
                stage3_pipe_mip_base[ADDR_WIDTH-1:16];
            stage4_offset_high0 <= stage3_offset0[ADDR_WIDTH-1:16];
            stage4_offset_high1 <= stage3_offset1[ADDR_WIDTH-1:16];
            stage4_offset_high2 <= stage3_offset2[ADDR_WIDTH-1:16];
            stage4_offset_high3 <= stage3_offset3[ADDR_WIDTH-1:16];
            stage4_addr_low0 <= stage3_addr_low_sum0[15:0];
            stage4_addr_low1 <= stage3_addr_low_sum1[15:0];
            stage4_addr_low2 <= stage3_addr_low_sum2[15:0];
            stage4_addr_low3 <= stage3_addr_low_sum3[15:0];
            stage4_addr_carry0 <= stage3_addr_low_sum0[16];
            stage4_addr_carry1 <= stage3_addr_low_sum1[16];
            stage4_addr_carry2 <= stage3_addr_low_sum2[16];
            stage4_addr_carry3 <= stage3_addr_low_sum3[16];
        end

        if (stage5_ready) begin
            stage5_slot <= stage4_slot;
            stage5_pixel <= stage4_pixel;
            stage5_last <= stage4_last;
            stage5_linear <= stage4_linear;
            stage5_frac_x <= stage4_frac_x;
            stage5_frac_y <= stage4_frac_y;
            stage5_addr0 <= {
                stage4_addr_high_sum0[BASE_HIGH_WIDTH-1:0],
                stage4_addr_low0
            };
            stage5_addr1 <= {
                stage4_addr_high_sum1[BASE_HIGH_WIDTH-1:0],
                stage4_addr_low1
            };
            stage5_addr2 <= {
                stage4_addr_high_sum2[BASE_HIGH_WIDTH-1:0],
                stage4_addr_low2
            };
            stage5_addr3 <= {
                stage4_addr_high_sum3[BASE_HIGH_WIDTH-1:0],
                stage4_addr_low3
            };
        end
    end

    always @(posedge clk) begin
        if (!resetn || flush) begin
            stage0_valid <= 1'b0;
            scale_low_valid <= 1'b0;
            stage1_valid <= 1'b0;
            stage2_valid <= 1'b0;
            row_low_valid <= 1'b0;
            stage3_valid <= 1'b0;
            stage4_valid <= 1'b0;
            stage5_valid <= 1'b0;
        end else begin
            if (stage0_ready)
                stage0_valid <= input_pipe_valid;
            if (scale_low_ready)
                scale_low_valid <= stage0_valid;
            if (stage1_ready)
                stage1_valid <= scale_low_valid;
            if (stage2_ready)
                stage2_valid <= stage1_valid;
            if (row_low_ready)
                row_low_valid <= stage2_fifo_output_valid;
            if (stage3_ready)
                stage3_valid <= row_low_valid;
            if (stage4_ready)
                stage4_valid <= stage3_fifo_output_valid;
            if (stage5_ready)
                stage5_valid <= stage4_valid;
        end
    end

endmodule
