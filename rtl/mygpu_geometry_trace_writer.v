`timescale 1ns / 1ps

/*
 * Optional post-clipping geometry capture.
 *
 * The geometry frontend emits one header and three 256-bit screen-space
 * vertex records per triangle.  This writer preserves those accepted tokens
 * in the two DDR staging arrays consumed by the DRM geometry-trace ioctl.
 * It is idle and disconnected from AXI during ordinary rendering.
 */
module mygpu_geometry_trace_writer #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer M_AXI_ID_WIDTH = 4,
    parameter [31:0] VERTEX_BASE_ADDR = 32'h90a0_0000,
    parameter [31:0] PRIMITIVE_BASE_ADDR = 32'h90c0_0000,
    parameter integer MAX_TRACE_TRIANGLES = 21845
) (
    input wire clk,
    input wire resetn,
    input wire frame_start,
    input wire start,
    input wire [255:0] header,
    input wire [255:0] vertex0,
    input wire [255:0] vertex1,
    input wire [255:0] vertex2,
    output reg busy,
    output reg done,
    output reg error,
    output reg [1:0] error_resp,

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
    output wire [(DATA_WIDTH/8)-1:0] m_axi_wstrb,
    output wire m_axi_wlast,
    output wire m_axi_wvalid,
    input wire m_axi_wready,

    input wire [1:0] m_axi_bresp,
    input wire m_axi_bvalid,
    output wire m_axi_bready
);

    localparam [1:0] AXI_RESP_OKAY = 2'b00;
    localparam [2:0] ST_IDLE = 3'd0;
    localparam [2:0] ST_VERTEX_AW = 3'd1;
    localparam [2:0] ST_VERTEX_W = 3'd2;
    localparam [2:0] ST_VERTEX_B = 3'd3;
    localparam [2:0] ST_PRIMITIVE_AW = 3'd4;
    localparam [2:0] ST_PRIMITIVE_W = 3'd5;
    localparam [2:0] ST_PRIMITIVE_B = 3'd6;

    reg [2:0] state;
    reg [2:0] vertex_beat;
    reg [31:0] vertex_addr_q;
    reg [31:0] primitive_addr_q;
    reg [15:0] vertex_index_q;
    reg [31:0] triangle_count_q;
    reg [255:0] vertex0_q;
    reg [255:0] vertex1_q;
    reg [255:0] vertex2_q;
    reg [127:0] primitive_q;

    wire [31:0] primitive_flags = {
        9'd0,
        header[54:48],
        header[67:56],
        3'd0,
        header[55]
    };

    assign m_axi_awid = {M_AXI_ID_WIDTH{1'b0}};
    assign m_axi_awaddr = state == ST_VERTEX_AW ?
        {{(ADDR_WIDTH-32){1'b0}}, vertex_addr_q} :
        {{(ADDR_WIDTH-32){1'b0}}, primitive_addr_q};
    assign m_axi_awlen = state == ST_VERTEX_AW ? 8'd5 : 8'd0;
    assign m_axi_awsize = 3'd4;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awlock = 1'b0;
    assign m_axi_awcache = 4'b0011;
    assign m_axi_awprot = 3'b000;
    assign m_axi_awqos = 4'b0000;
    assign m_axi_awvalid = state == ST_VERTEX_AW ||
        state == ST_PRIMITIVE_AW;

    assign m_axi_wdata = state == ST_PRIMITIVE_W ? primitive_q :
        vertex_beat == 3'd0 ? vertex0_q[127:0] :
        vertex_beat == 3'd1 ? vertex0_q[255:128] :
        vertex_beat == 3'd2 ? vertex1_q[127:0] :
        vertex_beat == 3'd3 ? vertex1_q[255:128] :
        vertex_beat == 3'd4 ? vertex2_q[127:0] :
                              vertex2_q[255:128];
    assign m_axi_wstrb = {(DATA_WIDTH/8){1'b1}};
    assign m_axi_wlast = state == ST_PRIMITIVE_W ||
        (state == ST_VERTEX_W && vertex_beat == 3'd5);
    assign m_axi_wvalid = state == ST_VERTEX_W ||
        state == ST_PRIMITIVE_W;
    assign m_axi_bready = state == ST_VERTEX_B ||
        state == ST_PRIMITIVE_B;

    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            vertex_beat <= 3'd0;
            vertex_addr_q <= VERTEX_BASE_ADDR;
            primitive_addr_q <= PRIMITIVE_BASE_ADDR;
            vertex_index_q <= 16'd0;
            triangle_count_q <= 32'd0;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            error_resp <= AXI_RESP_OKAY;
        end else begin
            done <= 1'b0;
            error <= 1'b0;

            if (frame_start) begin
                state <= ST_IDLE;
                vertex_beat <= 3'd0;
                vertex_addr_q <= VERTEX_BASE_ADDR;
                primitive_addr_q <= PRIMITIVE_BASE_ADDR;
                vertex_index_q <= 16'd0;
                triangle_count_q <= 32'd0;
                busy <= 1'b0;
                error_resp <= AXI_RESP_OKAY;
            end else begin
                case (state)
                    ST_IDLE: begin
                        busy <= 1'b0;
                        if (start) begin
                            if (triangle_count_q >=
                                MAX_TRACE_TRIANGLES) begin
                                done <= 1'b1;
                                error <= 1'b1;
                                error_resp <= AXI_RESP_OKAY;
                            end else begin
                                vertex0_q <= vertex0;
                                vertex1_q <= vertex1;
                                vertex2_q <= vertex2;
                                primitive_q <= {
                                    primitive_flags,
                                    header[31:0],
                                    header[47:32],
                                    vertex_index_q + 16'd2,
                                    vertex_index_q + 16'd1,
                                    vertex_index_q
                                };
                                vertex_beat <= 3'd0;
                                busy <= 1'b1;
                                state <= ST_VERTEX_AW;
                            end
                        end
                    end

                    ST_VERTEX_AW: begin
                        if (m_axi_awready) begin
                            vertex_beat <= 3'd0;
                            state <= ST_VERTEX_W;
                        end
                    end

                    ST_VERTEX_W: begin
                        if (m_axi_wready) begin
                            if (vertex_beat == 3'd5)
                                state <= ST_VERTEX_B;
                            else
                                vertex_beat <= vertex_beat + 3'd1;
                        end
                    end

                    ST_VERTEX_B: begin
                        if (m_axi_bvalid) begin
                            if (m_axi_bresp != AXI_RESP_OKAY) begin
                                busy <= 1'b0;
                                done <= 1'b1;
                                error <= 1'b1;
                                error_resp <= m_axi_bresp;
                                state <= ST_IDLE;
                            end else begin
                                state <= ST_PRIMITIVE_AW;
                            end
                        end
                    end

                    ST_PRIMITIVE_AW: begin
                        if (m_axi_awready)
                            state <= ST_PRIMITIVE_W;
                    end

                    ST_PRIMITIVE_W: begin
                        if (m_axi_wready)
                            state <= ST_PRIMITIVE_B;
                    end

                    ST_PRIMITIVE_B: begin
                        if (m_axi_bvalid) begin
                            busy <= 1'b0;
                            done <= 1'b1;
                            if (m_axi_bresp != AXI_RESP_OKAY) begin
                                error <= 1'b1;
                                error_resp <= m_axi_bresp;
                            end else begin
                                vertex_addr_q <= vertex_addr_q + 32'd96;
                                primitive_addr_q <=
                                    primitive_addr_q + 32'd16;
                                vertex_index_q <= vertex_index_q + 16'd3;
                                triangle_count_q <=
                                    triangle_count_q + 32'd1;
                            end
                            state <= ST_IDLE;
                        end
                    end

                    default: begin
                        busy <= 1'b0;
                        done <= 1'b1;
                        error <= 1'b1;
                        error_resp <= AXI_RESP_OKAY;
                        state <= ST_IDLE;
                    end
                endcase
            end
        end
    end

endmodule
