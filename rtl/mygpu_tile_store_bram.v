`timescale 1ns / 1ps

module mygpu_tile_store_bram_bank #(
    parameter [1:0] BANK_ID = 2'd0,
    parameter signed [31:0] DEPTH_CLEAR = 32'sh7fff_ffff
) (
    input wire clk,
    input wire resetn,
    input wire clear_valid,
    input wire flush_mode,

    input wire [5:0] raster_read_addr,
    output wire raster_read_valid,
    output wire signed [31:0] raster_read_depth,
    output wire [31:0] raster_read_color,

    input wire raster_write_en,
    input wire raster_write_depth_en,
    input wire [5:0] raster_write_addr,
    input wire signed [31:0] raster_write_depth,
    input wire [31:0] raster_write_color,

    input wire [5:0] flush_read_addr0,
    input wire [5:0] flush_read_addr1,
    output wire flush_read_valid0,
    output wire [31:0] flush_read_color0,
    output wire flush_read_valid1,
    output wire [31:0] flush_read_color1,
    input wire watch_enable,
    input wire [5:0] watch_addr,
    input wire [31:0] write_triangle,
    output reg watch_valid,
    output reg [127:0] watch_data
);

    // Color and Z always use the same two addresses.  Keep them in one
    // 64-bit true-dual-port bank so a quad bank consumes one RAMB36 instead
    // of a RAMB36 plus a RAMB18 and, more importantly, only one physical
    // BRAM address/control network.  The two 32-bit halves retain independent
    // write enables through the RAM byte enables.
    (* ram_style = "block", cascade_height = 1 *)
    reg [63:0] pixel_mem [0:63];

    reg [63:0] color_valid;
    reg [63:0] depth_valid;
    reg color_valid_a_q;
    reg color_valid_b_q;
    reg depth_valid_a_q;
    reg clear_valid_q;
    reg [63:0] pixel_a_q;
    reg [63:0] pixel_b_q;

    wire [5:0] port_a_addr =
        flush_mode ? flush_read_addr0 : raster_read_addr;
    wire [5:0] port_b_addr = raster_write_en ? raster_write_addr :
        (flush_mode ? flush_read_addr1 : raster_write_addr);
    wire color_write_en = raster_write_en;
    wire depth_write_en = color_write_en && raster_write_depth_en;

    assign raster_read_valid = color_valid_a_q;
    assign raster_read_depth =
        depth_valid_a_q ? $signed(pixel_a_q[63:32]) : DEPTH_CLEAR;
    assign raster_read_color = pixel_a_q[31:0];
    assign flush_read_valid0 = color_valid_a_q;
    assign flush_read_color0 = pixel_a_q[31:0];
    assign flush_read_valid1 = color_valid_b_q;
    assign flush_read_color1 = pixel_b_q[31:0];

    always @(posedge clk) begin
        pixel_a_q <= pixel_mem[port_a_addr];
    end

    always @(posedge clk) begin
        pixel_b_q <= pixel_mem[port_b_addr];
        if (color_write_en)
            pixel_mem[port_b_addr][31:0] <= raster_write_color;
        if (depth_write_en)
            pixel_mem[port_b_addr][63:32] <= raster_write_depth;
    end

    // Observe the actual memory port enable/address, including a simultaneous
    // validity clear. This does not read, mux or stall the BRAM write port.
    always @(posedge clk) begin
        watch_valid <= resetn && watch_enable && color_write_en &&
                       port_b_addr == watch_addr;
        if (watch_enable && color_write_en && port_b_addr == watch_addr)
            watch_data <= {
                15'd0, (resetn && !clear_valid_q), 8'd0, BANK_ID, port_b_addr,
                write_triangle, raster_write_depth, raster_write_color};
    end

    always @(posedge clk) begin
        if (!resetn)
            clear_valid_q <= 1'b0;
        else
            clear_valid_q <= clear_valid;
    end

    always @(posedge clk) begin
        if (!resetn || clear_valid_q) begin
            color_valid <= 64'd0;
            depth_valid <= 64'd0;
            color_valid_a_q <= 1'b0;
            color_valid_b_q <= 1'b0;
            depth_valid_a_q <= 1'b0;
        end else begin
            color_valid_a_q <= color_valid[port_a_addr];
            color_valid_b_q <= color_valid[port_b_addr];
            depth_valid_a_q <= depth_valid[port_a_addr];
            if (color_write_en)
                color_valid[port_b_addr] <= 1'b1;
            if (depth_write_en)
                depth_valid[port_b_addr] <= 1'b1;
        end
    end

endmodule

module mygpu_tile_store_bram #(
    parameter integer DATA_WIDTH = 128,
    parameter signed [31:0] DEPTH_CLEAR = 32'sh7fff_ffff
) (
    input wire clk,
    input wire resetn,
    input wire clear_valid,
    input wire [31:0] clear_color,
    input wire flush_mode,

    input wire [5:0] raster_read_addr0,
    output wire raster_read_valid0,
    output wire signed [31:0] raster_read_depth0,
    output wire [31:0] raster_read_color0,
    input wire raster_write_en0,
    input wire raster_write_depth_en0,
    input wire [5:0] raster_write_addr0,
    input wire signed [31:0] raster_write_depth0,
    input wire [31:0] raster_write_color0,

    input wire [5:0] raster_read_addr1,
    output wire raster_read_valid1,
    output wire signed [31:0] raster_read_depth1,
    output wire [31:0] raster_read_color1,
    input wire raster_write_en1,
    input wire raster_write_depth_en1,
    input wire [5:0] raster_write_addr1,
    input wire signed [31:0] raster_write_depth1,
    input wire [31:0] raster_write_color1,

    input wire [5:0] raster_read_addr2,
    output wire raster_read_valid2,
    output wire signed [31:0] raster_read_depth2,
    output wire [31:0] raster_read_color2,
    input wire raster_write_en2,
    input wire raster_write_depth_en2,
    input wire [5:0] raster_write_addr2,
    input wire signed [31:0] raster_write_depth2,
    input wire [31:0] raster_write_color2,

    input wire [5:0] raster_read_addr3,
    output wire raster_read_valid3,
    output wire signed [31:0] raster_read_depth3,
    output wire [31:0] raster_read_color3,
    input wire raster_write_en3,
    input wire raster_write_depth_en3,
    input wire [5:0] raster_write_addr3,
    input wire signed [31:0] raster_write_depth3,
    input wire [31:0] raster_write_color3,

    input wire [7:0] flush_read_index,
    output wire [DATA_WIDTH-1:0] flush_read_data,
    output reg [3:0] flush_read_valid_mask,
    input wire watch_enable,
    input wire [1:0] watch_bank,
    input wire [5:0] watch_addr,
    input wire [31:0] write_triangle,
    output reg watch_valid,
    output reg [127:0] watch_data
);

    wire [5:0] flush_bank_addr0 = {
        flush_read_index[7:5], flush_read_index[3:1]
    };
    wire [5:0] flush_bank_addr1 = flush_bank_addr0 + 6'd1;

    wire flush_valid00;
    wire [31:0] flush_color00;
    wire flush_valid01;
    wire [31:0] flush_color01;
    wire flush_valid10;
    wire [31:0] flush_color10;
    wire flush_valid11;
    wire [31:0] flush_color11;
    wire flush_valid20;
    wire [31:0] flush_color20;
    wire flush_valid21;
    wire [31:0] flush_color21;
    wire flush_valid30;
    wire [31:0] flush_color30;
    wire flush_valid31;
    wire [31:0] flush_color31;
    reg flush_y_odd_q;
    wire [3:0] bank_watch_valid;
    wire [127:0] bank_watch_data0, bank_watch_data1;
    wire [127:0] bank_watch_data2, bank_watch_data3;

    always @(posedge clk) begin
        watch_valid <= resetn && |bank_watch_valid;
        if (|bank_watch_valid)
            watch_data <=
                ({128{bank_watch_valid[0]}} & bank_watch_data0) |
                ({128{bank_watch_valid[1]}} & bank_watch_data1) |
                ({128{bank_watch_valid[2]}} & bank_watch_data2) |
                ({128{bank_watch_valid[3]}} & bank_watch_data3);
    end

    wire [31:0] flush_pixel0 = flush_y_odd_q ?
        (flush_valid20 ? flush_color20 : clear_color) :
        (flush_valid00 ? flush_color00 : clear_color);
    wire [31:0] flush_pixel1 = flush_y_odd_q ?
        (flush_valid30 ? flush_color30 : clear_color) :
        (flush_valid10 ? flush_color10 : clear_color);
    wire [31:0] flush_pixel2 = flush_y_odd_q ?
        (flush_valid21 ? flush_color21 : clear_color) :
        (flush_valid01 ? flush_color01 : clear_color);
    wire [31:0] flush_pixel3 = flush_y_odd_q ?
        (flush_valid31 ? flush_color31 : clear_color) :
        (flush_valid11 ? flush_color11 : clear_color);
    reg [DATA_WIDTH-1:0] flush_read_data_q;

    assign flush_read_data = flush_read_data_q;

    always @(posedge clk) begin
        if (!resetn)
            flush_y_odd_q <= 1'b0;
        else if (flush_mode)
            flush_y_odd_q <= flush_read_index[4];
    end

    // The writer already waits two cycles after changing flush_read_index.
    // Use the second cycle as a physical boundary between the four BRAM banks
    // and the AXI write-data register instead of routing BRAM outputs across
    // the complete backend lane in one 400 MHz cycle.
    always @(posedge clk) begin
        flush_read_data_q <= {
            flush_pixel3, flush_pixel2, flush_pixel1, flush_pixel0
        };
        flush_read_valid_mask <= flush_y_odd_q ?
            {flush_valid31, flush_valid21, flush_valid30, flush_valid20} :
            {flush_valid11, flush_valid01, flush_valid10, flush_valid00};
    end

    mygpu_tile_store_bram_bank #(
        .DEPTH_CLEAR(DEPTH_CLEAR), .BANK_ID(2'd0)
    ) bank0 (
        .clk(clk), .resetn(resetn), .clear_valid(clear_valid),
        .flush_mode(flush_mode),
        .raster_read_addr(raster_read_addr0),
        .raster_read_valid(raster_read_valid0),
        .raster_read_depth(raster_read_depth0),
        .raster_read_color(raster_read_color0),
        .raster_write_en(raster_write_en0),
        .raster_write_depth_en(raster_write_depth_en0),
        .raster_write_addr(raster_write_addr0),
        .raster_write_depth(raster_write_depth0),
        .raster_write_color(raster_write_color0),
        .flush_read_addr0(flush_bank_addr0),
        .flush_read_addr1(flush_bank_addr1),
        .flush_read_valid0(flush_valid00),
        .flush_read_color0(flush_color00),
        .flush_read_valid1(flush_valid01),
        .flush_read_color1(flush_color01),
        .watch_enable(watch_enable && watch_bank == 2'd0),
        .watch_addr(watch_addr), .write_triangle(write_triangle),
        .watch_valid(bank_watch_valid[0]),
        .watch_data(bank_watch_data0)
    );

    mygpu_tile_store_bram_bank #(
        .DEPTH_CLEAR(DEPTH_CLEAR), .BANK_ID(2'd1)
    ) bank1 (
        .clk(clk), .resetn(resetn), .clear_valid(clear_valid),
        .flush_mode(flush_mode),
        .raster_read_addr(raster_read_addr1),
        .raster_read_valid(raster_read_valid1),
        .raster_read_depth(raster_read_depth1),
        .raster_read_color(raster_read_color1),
        .raster_write_en(raster_write_en1),
        .raster_write_depth_en(raster_write_depth_en1),
        .raster_write_addr(raster_write_addr1),
        .raster_write_depth(raster_write_depth1),
        .raster_write_color(raster_write_color1),
        .flush_read_addr0(flush_bank_addr0),
        .flush_read_addr1(flush_bank_addr1),
        .flush_read_valid0(flush_valid10),
        .flush_read_color0(flush_color10),
        .flush_read_valid1(flush_valid11),
        .flush_read_color1(flush_color11),
        .watch_enable(watch_enable && watch_bank == 2'd1),
        .watch_addr(watch_addr), .write_triangle(write_triangle),
        .watch_valid(bank_watch_valid[1]),
        .watch_data(bank_watch_data1)
    );

    mygpu_tile_store_bram_bank #(
        .DEPTH_CLEAR(DEPTH_CLEAR), .BANK_ID(2'd2)
    ) bank2 (
        .clk(clk), .resetn(resetn), .clear_valid(clear_valid),
        .flush_mode(flush_mode),
        .raster_read_addr(raster_read_addr2),
        .raster_read_valid(raster_read_valid2),
        .raster_read_depth(raster_read_depth2),
        .raster_read_color(raster_read_color2),
        .raster_write_en(raster_write_en2),
        .raster_write_depth_en(raster_write_depth_en2),
        .raster_write_addr(raster_write_addr2),
        .raster_write_depth(raster_write_depth2),
        .raster_write_color(raster_write_color2),
        .flush_read_addr0(flush_bank_addr0),
        .flush_read_addr1(flush_bank_addr1),
        .flush_read_valid0(flush_valid20),
        .flush_read_color0(flush_color20),
        .flush_read_valid1(flush_valid21),
        .flush_read_color1(flush_color21),
        .watch_enable(watch_enable && watch_bank == 2'd2),
        .watch_addr(watch_addr), .write_triangle(write_triangle),
        .watch_valid(bank_watch_valid[2]),
        .watch_data(bank_watch_data2)
    );

    mygpu_tile_store_bram_bank #(
        .DEPTH_CLEAR(DEPTH_CLEAR), .BANK_ID(2'd3)
    ) bank3 (
        .clk(clk), .resetn(resetn), .clear_valid(clear_valid),
        .flush_mode(flush_mode),
        .raster_read_addr(raster_read_addr3),
        .raster_read_valid(raster_read_valid3),
        .raster_read_depth(raster_read_depth3),
        .raster_read_color(raster_read_color3),
        .raster_write_en(raster_write_en3),
        .raster_write_depth_en(raster_write_depth_en3),
        .raster_write_addr(raster_write_addr3),
        .raster_write_depth(raster_write_depth3),
        .raster_write_color(raster_write_color3),
        .flush_read_addr0(flush_bank_addr0),
        .flush_read_addr1(flush_bank_addr1),
        .flush_read_valid0(flush_valid30),
        .flush_read_color0(flush_color30),
        .flush_read_valid1(flush_valid31),
        .flush_read_color1(flush_color31),
        .watch_enable(watch_enable && watch_bank == 2'd3),
        .watch_addr(watch_addr), .write_triangle(write_triangle),
        .watch_valid(bank_watch_valid[3]),
        .watch_data(bank_watch_data3)
    );

endmodule
