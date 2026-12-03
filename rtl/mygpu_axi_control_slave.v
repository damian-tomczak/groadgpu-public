`timescale 1ns / 1ps

module mygpu_axi_control_slave #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer S_AXI_ID_WIDTH = 5,
    parameter [ADDR_WIDTH-1:0] CONTROL_OFFSET = 64'h00ff_0000,
    parameter [ADDR_WIDTH-1:0] CONTROL_ALIAS = 64'h0001_0000
) (
    input wire clk,
    input wire resetn,

    input wire [S_AXI_ID_WIDTH-1:0] s_axi_awid,
    input wire [ADDR_WIDTH-1:0] s_axi_awaddr,
    input wire [7:0] s_axi_awlen,
    input wire [2:0] s_axi_awsize,
    input wire [1:0] s_axi_awburst,
    input wire s_axi_awlock,
    input wire [3:0] s_axi_awcache,
    input wire [2:0] s_axi_awprot,
    input wire [3:0] s_axi_awqos,
    input wire s_axi_awvalid,
    output wire s_axi_awready,

    input wire [DATA_WIDTH-1:0] s_axi_wdata,
    input wire [(DATA_WIDTH/8)-1:0] s_axi_wstrb,
    input wire s_axi_wlast,
    input wire s_axi_wvalid,
    output wire s_axi_wready,

    output reg [S_AXI_ID_WIDTH-1:0] s_axi_bid,
    output reg [1:0] s_axi_bresp,
    output reg s_axi_bvalid,
    input wire s_axi_bready,

    input wire [S_AXI_ID_WIDTH-1:0] s_axi_arid,
    input wire [ADDR_WIDTH-1:0] s_axi_araddr,
    input wire [7:0] s_axi_arlen,
    input wire [2:0] s_axi_arsize,
    input wire [1:0] s_axi_arburst,
    input wire s_axi_arlock,
    input wire [3:0] s_axi_arcache,
    input wire [2:0] s_axi_arprot,
    input wire [3:0] s_axi_arqos,
    input wire s_axi_arvalid,
    output wire s_axi_arready,

    output reg [S_AXI_ID_WIDTH-1:0] s_axi_rid,
    output reg [DATA_WIDTH-1:0] s_axi_rdata,
    output reg [1:0] s_axi_rresp,
    output reg s_axi_rlast,
    output reg s_axi_rvalid,
    input wire s_axi_rready,

    output wire control_read_request_valid,
    input wire control_read_request_ready,
    output wire [ADDR_WIDTH-1:0] control_read_request_addr,
    input wire control_read_response_valid,
    output wire control_read_response_ready,
    input wire [DATA_WIDTH-1:0] control_read_response_data,

    output wire control_write_strobe,
    input wire control_write_ready,
    output wire [ADDR_WIDTH-1:0] control_write_addr,
    output wire [DATA_WIDTH-1:0] control_write_data,
    output wire [(DATA_WIDTH/8)-1:0] control_write_strb,
    output wire control_write_hit
);

    localparam [1:0] AXI_RESP_OKAY = 2'b00;

    reg rd_active;
    reg [ADDR_WIDTH-1:0] rd_addr;
    reg [7:0] rd_remaining;
    reg [2:0] rd_size;
    reg [1:0] rd_burst;
    reg rd_wait_response;

    reg wr_active;
    reg [7:0] wr_remaining;
    reg [S_AXI_ID_WIDTH-1:0] wr_id;
    reg [ADDR_WIDTH-1:0] wr_addr;
    reg [2:0] wr_size;
    reg [1:0] wr_burst;

    function [ADDR_WIDTH-1:0] burst_increment;
        input [2:0] size;
        begin
            burst_increment = {{(ADDR_WIDTH-1){1'b0}}, 1'b1} << size;
        end
    endfunction

    wire [ADDR_WIDTH-1:0] rd_next_addr = rd_addr + burst_increment(rd_size);
    assign s_axi_arready = !rd_active && !s_axi_rvalid;
    assign s_axi_awready = !wr_active && !s_axi_bvalid;
    assign s_axi_wready = wr_active && control_write_ready;

    assign control_read_request_valid =
        rd_active && !rd_wait_response && !s_axi_rvalid;
    assign control_read_request_addr = rd_addr;
    assign control_read_response_ready =
        rd_wait_response && !s_axi_rvalid;

    assign control_write_strobe = s_axi_wvalid && s_axi_wready;
    assign control_write_addr = wr_addr;
    assign control_write_data = s_axi_wdata;
    assign control_write_strb = s_axi_wstrb;

    mygpu_control_addr_decode #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .CONTROL_OFFSET(CONTROL_OFFSET),
        .CONTROL_ALIAS(CONTROL_ALIAS)
    ) write_addr_decode (
        .addr(wr_addr),
        .local_addr(),
        .control_hit(control_write_hit)
    );

    wire unused_axi_inputs = ^{
        s_axi_awlock,
        s_axi_awcache,
        s_axi_awprot,
        s_axi_awqos,
        s_axi_arlock,
        s_axi_arcache,
        s_axi_arprot,
        s_axi_arqos
    };

    always @(posedge clk) begin
        if (!resetn) begin
            rd_active <= 1'b0;
            rd_addr <= {ADDR_WIDTH{1'b0}};
            rd_remaining <= 8'd0;
            rd_size <= 3'd0;
            rd_burst <= 2'b01;
            rd_wait_response <= 1'b0;
            s_axi_rid <= {S_AXI_ID_WIDTH{1'b0}};
            s_axi_rdata <= {DATA_WIDTH{1'b0}};
            s_axi_rresp <= AXI_RESP_OKAY;
            s_axi_rlast <= 1'b0;
            s_axi_rvalid <= 1'b0;

            wr_active <= 1'b0;
            wr_remaining <= 8'd0;
            wr_id <= {S_AXI_ID_WIDTH{1'b0}};
            wr_addr <= {ADDR_WIDTH{1'b0}};
            wr_size <= 3'd0;
            wr_burst <= 2'b01;
            s_axi_bid <= {S_AXI_ID_WIDTH{1'b0}};
            s_axi_bresp <= AXI_RESP_OKAY;
            s_axi_bvalid <= 1'b0;
        end else begin
            if (s_axi_bvalid && s_axi_bready) begin
                s_axi_bvalid <= 1'b0;
            end

            if (s_axi_arvalid && s_axi_arready) begin
                rd_active <= 1'b1;
                rd_addr <= s_axi_araddr;
                rd_remaining <= s_axi_arlen;
                rd_size <= s_axi_arsize;
                rd_burst <= s_axi_arburst;
                s_axi_rid <= s_axi_arid;
            end

            if (control_read_request_valid &&
                control_read_request_ready) begin
                rd_wait_response <= 1'b1;
            end

            if (control_read_response_valid &&
                control_read_response_ready) begin
                rd_wait_response <= 1'b0;
                s_axi_rdata <= control_read_response_data;
                s_axi_rresp <= AXI_RESP_OKAY;
                s_axi_rlast <= (rd_remaining == 8'd0);
                s_axi_rvalid <= 1'b1;
            end else if (s_axi_rvalid && s_axi_rready) begin
                if (rd_remaining == 8'd0) begin
                    rd_active <= 1'b0;
                    s_axi_rvalid <= 1'b0;
                    s_axi_rlast <= 1'b0;
                end else begin
                    if (rd_burst != 2'b00) begin
                        rd_addr <= rd_next_addr;
                    end
                    rd_remaining <= rd_remaining - 8'd1;
                    s_axi_rvalid <= 1'b0;
                    s_axi_rlast <= 1'b0;
                end
            end

            if (s_axi_awvalid && s_axi_awready) begin
                wr_active <= 1'b1;
                wr_remaining <= s_axi_awlen;
                wr_id <= s_axi_awid;
                wr_addr <= s_axi_awaddr;
                wr_size <= s_axi_awsize;
                wr_burst <= s_axi_awburst;
            end

            if (control_write_strobe) begin
                if (s_axi_wlast || wr_remaining == 8'd0) begin
                    wr_active <= 1'b0;
                    s_axi_bid <= wr_id;
                    s_axi_bresp <= AXI_RESP_OKAY;
                    s_axi_bvalid <= 1'b1;
                end else begin
                    wr_remaining <= wr_remaining - 8'd1;
                    if (wr_burst != 2'b00) begin
                        wr_addr <= wr_addr + burst_increment(wr_size);
                    end
                end
            end
        end
    end

endmodule
