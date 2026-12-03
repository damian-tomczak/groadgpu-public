`timescale 1ns / 1ps

module mygpu_axi_control_cdc #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer S_AXI_ID_WIDTH = 5,
    parameter [ADDR_WIDTH-1:0] CONTROL_OFFSET = 64'h00ff_0000,
    parameter [ADDR_WIDTH-1:0] CONTROL_ALIAS = 64'h0001_0000
) (
    input wire control_clk,
    input wire control_resetn,
    input wire gpu_clk,
    input wire gpu_resetn,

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

    output wire [S_AXI_ID_WIDTH-1:0] s_axi_bid,
    output wire [1:0] s_axi_bresp,
    output wire s_axi_bvalid,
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

    output wire [S_AXI_ID_WIDTH-1:0] s_axi_rid,
    output wire [DATA_WIDTH-1:0] s_axi_rdata,
    output wire [1:0] s_axi_rresp,
    output wire s_axi_rlast,
    output wire s_axi_rvalid,
    input wire s_axi_rready,

    output wire gpu_control_write_valid,
    input wire gpu_control_write_ready,
    output wire gpu_control_write_hit,
    output wire [ADDR_WIDTH-1:0] gpu_control_write_addr,
    output wire [DATA_WIDTH-1:0] gpu_control_write_data,
    output wire [(DATA_WIDTH/8)-1:0] gpu_control_write_strb,

    output wire gpu_control_read_request_valid,
    input wire gpu_control_read_request_ready,
    output wire [ADDR_WIDTH-1:0] gpu_control_read_request_addr,
    input wire gpu_control_read_response_valid,
    output wire gpu_control_read_response_ready,
    input wire [DATA_WIDTH-1:0] gpu_control_read_response_data
);

    localparam integer STRB_WIDTH = DATA_WIDTH / 8;
    localparam integer WRITE_FIFO_WIDTH =
        1 + ADDR_WIDTH + DATA_WIDTH + STRB_WIDTH;

    (* ASYNC_REG = "TRUE" *) reg gpu_resetn_control_meta;
    (* ASYNC_REG = "TRUE" *) reg gpu_resetn_control_sync;
    wire bridge_resetn = control_resetn && gpu_resetn_control_sync;

    always @(posedge control_clk) begin
        if (!control_resetn) begin
            gpu_resetn_control_meta <= 1'b0;
            gpu_resetn_control_sync <= 1'b0;
        end else begin
            gpu_resetn_control_meta <= gpu_resetn;
            gpu_resetn_control_sync <= gpu_resetn_control_meta;
        end
    end

    wire read_request_valid_control;
    wire read_request_ready_control;
    wire [ADDR_WIDTH-1:0] read_request_addr_control;
    wire read_response_valid_control;
    wire read_response_ready_control;
    wire [DATA_WIDTH-1:0] read_response_data_control;
    wire write_valid_control;
    wire write_ready_control;
    wire write_hit_control;
    wire [ADDR_WIDTH-1:0] write_addr_control;
    wire [DATA_WIDTH-1:0] write_data_control;
    wire [STRB_WIDTH-1:0] write_strb_control;

    mygpu_axi_control_slave #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .S_AXI_ID_WIDTH(S_AXI_ID_WIDTH),
        .CONTROL_OFFSET(CONTROL_OFFSET),
        .CONTROL_ALIAS(CONTROL_ALIAS)
    ) axi_slave (
        .clk(control_clk),
        .resetn(bridge_resetn),
        .s_axi_awid(s_axi_awid),
        .s_axi_awaddr(s_axi_awaddr),
        .s_axi_awlen(s_axi_awlen),
        .s_axi_awsize(s_axi_awsize),
        .s_axi_awburst(s_axi_awburst),
        .s_axi_awlock(s_axi_awlock),
        .s_axi_awcache(s_axi_awcache),
        .s_axi_awprot(s_axi_awprot),
        .s_axi_awqos(s_axi_awqos),
        .s_axi_awvalid(s_axi_awvalid),
        .s_axi_awready(s_axi_awready),
        .s_axi_wdata(s_axi_wdata),
        .s_axi_wstrb(s_axi_wstrb),
        .s_axi_wlast(s_axi_wlast),
        .s_axi_wvalid(s_axi_wvalid),
        .s_axi_wready(s_axi_wready),
        .s_axi_bid(s_axi_bid),
        .s_axi_bresp(s_axi_bresp),
        .s_axi_bvalid(s_axi_bvalid),
        .s_axi_bready(s_axi_bready),
        .s_axi_arid(s_axi_arid),
        .s_axi_araddr(s_axi_araddr),
        .s_axi_arlen(s_axi_arlen),
        .s_axi_arsize(s_axi_arsize),
        .s_axi_arburst(s_axi_arburst),
        .s_axi_arlock(s_axi_arlock),
        .s_axi_arcache(s_axi_arcache),
        .s_axi_arprot(s_axi_arprot),
        .s_axi_arqos(s_axi_arqos),
        .s_axi_arvalid(s_axi_arvalid),
        .s_axi_arready(s_axi_arready),
        .s_axi_rid(s_axi_rid),
        .s_axi_rdata(s_axi_rdata),
        .s_axi_rresp(s_axi_rresp),
        .s_axi_rlast(s_axi_rlast),
        .s_axi_rvalid(s_axi_rvalid),
        .s_axi_rready(s_axi_rready),
        .control_read_request_valid(read_request_valid_control),
        .control_read_request_ready(read_request_ready_control),
        .control_read_request_addr(read_request_addr_control),
        .control_read_response_valid(read_response_valid_control),
        .control_read_response_ready(read_response_ready_control),
        .control_read_response_data(read_response_data_control),
        .control_write_strobe(write_valid_control),
        .control_write_ready(write_ready_control),
        .control_write_addr(write_addr_control),
        .control_write_data(write_data_control),
        .control_write_strb(write_strb_control),
        .control_write_hit(write_hit_control)
    );

    wire [WRITE_FIFO_WIDTH-1:0] write_fifo_data_gpu;
    mygpu_async_fifo #(
        .WIDTH(WRITE_FIFO_WIDTH),
        .ADDR_WIDTH(2)
    ) control_write_cdc (
        .wr_clk(control_clk),
        .wr_resetn(bridge_resetn),
        .wr_valid(write_valid_control),
        .wr_ready(write_ready_control),
        .wr_data({write_hit_control, write_addr_control,
                  write_data_control, write_strb_control}),
        .rd_clk(gpu_clk),
        .rd_resetn(gpu_resetn),
        .rd_valid(gpu_control_write_valid),
        .rd_ready(gpu_control_write_ready),
        .rd_data(write_fifo_data_gpu)
    );

    assign {gpu_control_write_hit,
            gpu_control_write_addr,
            gpu_control_write_data,
            gpu_control_write_strb} = write_fifo_data_gpu;

    wire read_request_fifo_valid_gpu;
    wire read_request_fifo_ready_gpu;
    wire [ADDR_WIDTH-1:0] read_request_fifo_data_gpu;
    reg read_request_stage_valid;
    (* DONT_TOUCH = "TRUE" *) reg [ADDR_WIDTH-1:0]
        read_request_stage_addr;

    mygpu_async_fifo #(
        .WIDTH(ADDR_WIDTH),
        .ADDR_WIDTH(2)
    ) control_read_request_cdc (
        .wr_clk(control_clk),
        .wr_resetn(bridge_resetn),
        .wr_valid(read_request_valid_control),
        .wr_ready(read_request_ready_control),
        .wr_data(read_request_addr_control),
        .rd_clk(gpu_clk),
        .rd_resetn(gpu_resetn),
        .rd_valid(read_request_fifo_valid_gpu),
        .rd_ready(read_request_fifo_ready_gpu),
        .rd_data(read_request_fifo_data_gpu)
    );

    // The control address drives a wide status/debug mux in the GPU domain.
    // Keep one elastic fabric stage after the BRAM-backed asynchronous FIFO so
    // BRAM clock-to-out and that high-fanout decode are separate 400 MHz paths.
    // DONT_TOUCH preserves this architectural boundary during implementation;
    // without it Vivado can merge the address stage back through the read mux.
    assign read_request_fifo_ready_gpu =
        !read_request_stage_valid || gpu_control_read_request_ready;
    assign gpu_control_read_request_valid = read_request_stage_valid;
    assign gpu_control_read_request_addr = read_request_stage_addr;

    always @(posedge gpu_clk) begin
        if (!gpu_resetn) begin
            read_request_stage_valid <= 1'b0;
        end else if (read_request_fifo_ready_gpu) begin
            read_request_stage_valid <= read_request_fifo_valid_gpu;
            if (read_request_fifo_valid_gpu)
                read_request_stage_addr <= read_request_fifo_data_gpu;
        end
    end

    reg read_response_stage_valid;
    reg [DATA_WIDTH-1:0] read_response_stage_data;
    wire read_response_fifo_ready;

    // The control read mux spans many GPU status/debug registers. Terminate
    // that mux in ordinary fabric registers before the asynchronous FIFO so
    // its BRAM write-port setup time is not part of the GPU timing path. This
    // elastic stage can consume and replace one response every cycle.
    assign gpu_control_read_response_ready =
        !read_response_stage_valid || read_response_fifo_ready;

    always @(posedge gpu_clk) begin
        if (!gpu_resetn) begin
            read_response_stage_valid <= 1'b0;
        end else if (gpu_control_read_response_ready) begin
            read_response_stage_valid <= gpu_control_read_response_valid;
            if (gpu_control_read_response_valid)
                read_response_stage_data <= gpu_control_read_response_data;
        end
    end

    mygpu_async_fifo #(
        .WIDTH(DATA_WIDTH),
        .ADDR_WIDTH(2)
    ) control_read_response_cdc (
        .wr_clk(gpu_clk),
        .wr_resetn(gpu_resetn),
        .wr_valid(read_response_stage_valid),
        .wr_ready(read_response_fifo_ready),
        .wr_data(read_response_stage_data),
        .rd_clk(control_clk),
        .rd_resetn(bridge_resetn),
        .rd_valid(read_response_valid_control),
        .rd_ready(read_response_ready_control),
        .rd_data(read_response_data_control)
    );

endmodule
