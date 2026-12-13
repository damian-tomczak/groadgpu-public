`timescale 1ns / 1ps

module mygpu_framebuffer_writer #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer M_AXI_ID_WIDTH = 4,
    parameter integer TILE_WIDTH = 16,
    parameter integer TILE_HEIGHT = 16,
    parameter integer AXI_PIXELS_PER_BEAT = 4,
    parameter integer FB_STRIDE_BYTES = 5120,
    parameter integer STRB_WIDTH = DATA_WIDTH / 8
) (
    input wire clk,
    input wire resetn,

    input wire start,
    input wire [63:0] target_base_addr,
    input wire [31:0] framebuffer_stride_bytes,
    input wire [10:0] tile_x_base,
    input wire [9:0] tile_y_base,
    output wire [7:0] tile_read_index,
    output wire tile_read_capture,
    input wire [DATA_WIDTH-1:0] tile_read_data,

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
    output wire m_axi_wlast,
    output reg m_axi_wvalid,
    input wire m_axi_wready,

    input wire [1:0] m_axi_bresp,
    input wire m_axi_bvalid,
    output wire m_axi_bready,

    output reg [31:0] debug_aw_stall_cycles,
    output reg [31:0] debug_w_stall_cycles,
    output reg [1:0] debug_last_bresp
);

    localparam [1:0] AXI_RESP_OKAY = 2'b00;
    localparam [3:0] ST_IDLE = 4'd0;
    localparam [3:0] ST_ADDR_MUL = 4'd1;
    localparam [3:0] ST_FIRST_ROW_ADDR_ISSUE = 4'd2;
    localparam [3:0] ST_ROW_AW = 4'd3;
    localparam [3:0] ST_ROW_READ_WAIT0 = 4'd4;
    localparam [3:0] ST_ROW_READ_WAIT1 = 4'd5;
    localparam [3:0] ST_ROW_LOAD = 4'd6;
    localparam [3:0] ST_ROW_WRITE = 4'd7;
    localparam [3:0] ST_WAIT_B = 4'd8;
    localparam [3:0] ST_ADDR_MUL_WAIT = 4'd9;
    localparam [3:0] ST_ROW_ADDR_WAIT = 4'd10;
    localparam integer FB_STRIDE_WIDTH = $clog2(FB_STRIDE_BYTES + 1);
    localparam integer ROW_OFFSET_WIDTH = FB_STRIDE_WIDTH + 10;
    localparam [3:0] TILE_LAST_Y = TILE_HEIGHT - 1;
    localparam [3:0] TILE_FLUSH_LAST_X = TILE_WIDTH - AXI_PIXELS_PER_BEAT;
    localparam [3:0] TILE_BEAT_STEP = AXI_PIXELS_PER_BEAT;
    localparam [7:0] TILE_ROW_BURST_LEN = (TILE_WIDTH / AXI_PIXELS_PER_BEAT) - 1;

    reg [3:0] state;
    reg [3:0] flush_x_rel;
    reg [3:0] flush_y_rel;
    reg [4:0] outstanding_b;
    reg [7:0] tile_read_index_reg;
    reg [DATA_WIDTH-1:0] m_axi_wdata_reg;
    reg [63:0] target_base_addr_reg;
    reg [FB_STRIDE_WIDTH-1:0] framebuffer_stride_bytes_reg;
    reg [9:0] tile_y_base_reg;
    reg [12:0] tile_x_byte_offset_reg;
    reg [ROW_OFFSET_WIDTH-1:0] row_byte_offset_reg;
    reg row_mul_in_valid;
    wire row_mul_out_valid;
    wire [ROW_OFFSET_WIDTH-1:0] row_mul_product;
    reg addr_add_in_valid;
    reg [ADDR_WIDTH-1:0] addr_add_base;
    reg [ADDR_WIDTH-1:0] addr_add_offset;
    wire addr_add_out_valid;
    wire signed [63:0] addr_add_result;

    wire m_axi_aw_hs = m_axi_awvalid && m_axi_awready;
    wire m_axi_b_hs = m_axi_bvalid && m_axi_bready;
    wire load_tile_beat = state == ST_ROW_LOAD;
    wire tile_beat_written = state == ST_ROW_WRITE && m_axi_wvalid && m_axi_wready;
    wire flush_row_last_beat = flush_x_rel == TILE_FLUSH_LAST_X;
    wire flush_tile_last_row = flush_y_rel == TILE_LAST_Y;
    wire [3:0] next_flush_x = flush_x_rel + TILE_BEAT_STEP;
    wire [3:0] next_flush_y = flush_y_rel + 4'd1;
    wire [ROW_OFFSET_WIDTH:0] initial_byte_offset =
        {1'b0, row_byte_offset_reg} +
        {{(ROW_OFFSET_WIDTH-12){1'b0}}, tile_x_byte_offset_reg};

    assign tile_read_index = tile_read_index_reg;
    assign tile_read_capture = resetn && load_tile_beat;
    assign m_axi_awid = {M_AXI_ID_WIDTH{1'b0}};
    assign m_axi_awlen = TILE_ROW_BURST_LEN;
    assign m_axi_awsize = 3'd4;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awlock = 1'b0;
    assign m_axi_awcache = 4'b0011;
    assign m_axi_awprot = 3'b000;
    assign m_axi_awqos = 4'b0000;
    assign m_axi_wdata = m_axi_wdata_reg;
    assign m_axi_wstrb = {STRB_WIDTH{1'b1}};
    assign m_axi_wlast = flush_row_last_beat;
    assign m_axi_bready = busy && outstanding_b != 5'd0;

    // Keep the tile-row address multiply behind local A/M/P registers.  The
    // writer start pulse only loads operands; it never drives DSP enables.
    mygpu_dsp_mul_chunk #(
        .A_WIDTH(FB_STRIDE_WIDTH),
        .B_WIDTH(10)
    ) row_offset_mul (
        .clk(clk),
        .resetn(resetn),
        .in_valid(row_mul_in_valid),
        .in_a(framebuffer_stride_bytes_reg),
        .in_b(tile_y_base_reg),
        .out_valid(row_mul_out_valid),
        .out_product(row_mul_product)
    );

    mygpu_s64_add_pipeline framebuffer_addr_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(addr_add_in_valid),
        .in_a(addr_add_base),
        .in_b(addr_add_offset),
        .out_valid(addr_add_out_valid),
        .out_value(addr_add_result)
    );

    // The resettable writer FSM and AXI valid bits are the visibility tokens
    // for these wide datapaths. Keep accepted job parameters, generated
    // addresses and write data out of the reset/FSM write mux.
    always @(posedge clk) begin
        if (!resetn) begin
            addr_add_in_valid <= 1'b0;
        end else begin
            addr_add_in_valid <= 1'b0;
            if (state == ST_IDLE && start) begin
                target_base_addr_reg <= target_base_addr;
                framebuffer_stride_bytes_reg <=
                    framebuffer_stride_bytes[FB_STRIDE_WIDTH-1:0];
                tile_y_base_reg <= tile_y_base;
                tile_x_byte_offset_reg <= {tile_x_base, 2'b00};
                row_byte_offset_reg <= {ROW_OFFSET_WIDTH{1'b0}};
            end else if (state == ST_ADDR_MUL_WAIT &&
                         row_mul_out_valid) begin
                row_byte_offset_reg <= row_mul_product;
            end

            if (state == ST_FIRST_ROW_ADDR_ISSUE) begin
                addr_add_base <= target_base_addr_reg;
                addr_add_offset <=
                    {{(ADDR_WIDTH-ROW_OFFSET_WIDTH-1){1'b0}},
                     initial_byte_offset};
                addr_add_in_valid <= 1'b1;
            end else if (tile_beat_written && flush_row_last_beat &&
                         !flush_tile_last_row) begin
                // Advance from the current row once its last data beat is accepted.
                addr_add_base <= m_axi_awaddr;
                addr_add_offset <=
                    {{(ADDR_WIDTH-FB_STRIDE_WIDTH){1'b0}},
                     framebuffer_stride_bytes_reg};
                addr_add_in_valid <= 1'b1;
            end

            if (addr_add_out_valid)
                m_axi_awaddr <= addr_add_result;

            if (load_tile_beat)
                m_axi_wdata_reg <= tile_read_data;
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            outstanding_b <= 5'd0;
            flush_x_rel <= 4'd0;
            flush_y_rel <= 4'd0;
            m_axi_awvalid <= 1'b0;
            m_axi_wvalid <= 1'b0;
            tile_read_index_reg <= 8'd0;
            row_mul_in_valid <= 1'b0;
            debug_aw_stall_cycles <= 32'd0;
            debug_w_stall_cycles <= 32'd0;
            debug_last_bresp <= AXI_RESP_OKAY;
        end else begin
            done <= 1'b0;
            error <= 1'b0;
            row_mul_in_valid <= 1'b0;

            case ({m_axi_aw_hs, m_axi_b_hs})
                2'b10: outstanding_b <= outstanding_b + 5'd1;
                2'b01: outstanding_b <= outstanding_b - 5'd1;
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
                ST_IDLE: begin
                    busy <= 1'b0;
                    outstanding_b <= 5'd0;
                    m_axi_awvalid <= 1'b0;
                    m_axi_wvalid <= 1'b0;
                    if (start) begin
                        busy <= 1'b1;
                        flush_x_rel <= 4'd0;
                        flush_y_rel <= 4'd0;
                        tile_read_index_reg <= 8'd0;
                        state <= ST_ADDR_MUL;
                    end
                end

                ST_ADDR_MUL: begin
                    row_mul_in_valid <= 1'b1;
                    state <= ST_ADDR_MUL_WAIT;
                end

                ST_ADDR_MUL_WAIT: begin
                    if (row_mul_out_valid) begin
                        state <= ST_FIRST_ROW_ADDR_ISSUE;
                    end
                end

                ST_FIRST_ROW_ADDR_ISSUE: begin
                    state <= ST_ROW_ADDR_WAIT;
                end

                ST_ROW_ADDR_WAIT: begin
                    if (addr_add_out_valid) begin
                        m_axi_awvalid <= 1'b1;
                        state <= ST_ROW_AW;
                    end
                end

                ST_ROW_AW: begin
                    if (m_axi_aw_hs) begin
                        m_axi_awvalid <= 1'b0;
                        tile_read_index_reg <= {
                            flush_y_rel,
                            flush_x_rel
                        };
                        state <= ST_ROW_READ_WAIT0;
                    end
                end

                ST_ROW_READ_WAIT0: begin
                    state <= ST_ROW_READ_WAIT1;
                end

                ST_ROW_READ_WAIT1: begin
                    state <= ST_ROW_LOAD;
                end

                ST_ROW_LOAD: begin
                    if (!m_axi_wvalid) begin
                        m_axi_wvalid <= 1'b1;
                    end
                    state <= ST_ROW_WRITE;
                end

                ST_ROW_WRITE: begin
                    if (tile_beat_written) begin
                        m_axi_wvalid <= 1'b0;
                        if (flush_row_last_beat) begin
                            if (flush_tile_last_row) begin
                                state <= ST_WAIT_B;
                            end else begin
                                flush_y_rel <= next_flush_y;
                                flush_x_rel <= 4'd0;
                                tile_read_index_reg <= {next_flush_y, 4'd0};
                                state <= ST_ROW_ADDR_WAIT;
                            end
                        end else begin
                            flush_x_rel <= next_flush_x;
                            tile_read_index_reg <= {flush_y_rel, next_flush_x};
                            state <= ST_ROW_READ_WAIT0;
                        end
                    end
                end

                ST_WAIT_B: begin
                    if (outstanding_b == 5'd0) begin
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= ST_IDLE;
                    end
                end

                default: begin
                    busy <= 1'b0;
                    done <= 1'b0;
                    error <= 1'b0;
                    outstanding_b <= 5'd0;
                    m_axi_awvalid <= 1'b0;
                    m_axi_wvalid <= 1'b0;
                    tile_read_index_reg <= 8'd0;
                    state <= ST_IDLE;
                end
            endcase
        end
    end

endmodule
