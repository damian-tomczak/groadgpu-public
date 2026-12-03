`timescale 1ns / 1ps

module tb_mygpu_framebuffer_writer;
    localparam [63:0] TARGET_BASE = 64'h0000_0000_9000_0000;
    localparam [31:0] STRIDE = 32'd5120;
    localparam [10:0] TILE_X = 11'd32;
    localparam [9:0] TILE_Y = 10'd7;
    localparam [63:0] FIRST_ADDR = TARGET_BASE + TILE_Y * STRIDE +
        TILE_X * 4;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    wire [7:0] tile_read_index;
    wire [127:0] tile_read_data = {4{24'd0, tile_read_index}};
    wire busy;
    wire done;
    wire error;
    wire [3:0] m_axi_awid;
    wire [63:0] m_axi_awaddr;
    wire [7:0] m_axi_awlen;
    wire [2:0] m_axi_awsize;
    wire [1:0] m_axi_awburst;
    wire m_axi_awlock;
    wire [3:0] m_axi_awcache;
    wire [2:0] m_axi_awprot;
    wire [3:0] m_axi_awqos;
    wire m_axi_awvalid;
    reg m_axi_awready = 1'b1;
    wire [127:0] m_axi_wdata;
    wire [15:0] m_axi_wstrb;
    wire m_axi_wlast;
    wire m_axi_wvalid;
    reg m_axi_wready = 1'b1;
    reg [1:0] m_axi_bresp = 2'b00;
    reg m_axi_bvalid = 1'b1;
    wire m_axi_bready;
    wire [31:0] debug_aw_stall_cycles;
    wire [31:0] debug_w_stall_cycles;
    wire [1:0] debug_last_bresp;

    integer aw_count = 0;
    integer w_count = 0;
    integer cycles = 0;
    reg failed = 1'b0;

    always #4 clk = ~clk;

    mygpu_framebuffer_writer dut (
        .clk(clk),
        .resetn(resetn),
        .start(start),
        .target_base_addr(TARGET_BASE),
        .framebuffer_stride_bytes(STRIDE),
        .tile_x_base(TILE_X),
        .tile_y_base(TILE_Y),
        .tile_read_index(tile_read_index),
        .tile_read_data(tile_read_data),
        .busy(busy),
        .done(done),
        .error(error),
        .m_axi_awid(m_axi_awid),
        .m_axi_awaddr(m_axi_awaddr),
        .m_axi_awlen(m_axi_awlen),
        .m_axi_awsize(m_axi_awsize),
        .m_axi_awburst(m_axi_awburst),
        .m_axi_awlock(m_axi_awlock),
        .m_axi_awcache(m_axi_awcache),
        .m_axi_awprot(m_axi_awprot),
        .m_axi_awqos(m_axi_awqos),
        .m_axi_awvalid(m_axi_awvalid),
        .m_axi_awready(m_axi_awready),
        .m_axi_wdata(m_axi_wdata),
        .m_axi_wstrb(m_axi_wstrb),
        .m_axi_wlast(m_axi_wlast),
        .m_axi_wvalid(m_axi_wvalid),
        .m_axi_wready(m_axi_wready),
        .m_axi_bresp(m_axi_bresp),
        .m_axi_bvalid(m_axi_bvalid),
        .m_axi_bready(m_axi_bready),
        .debug_aw_stall_cycles(debug_aw_stall_cycles),
        .debug_w_stall_cycles(debug_w_stall_cycles),
        .debug_last_bresp(debug_last_bresp)
    );

    always @(posedge clk) begin
        cycles <= cycles + 1;
        if (m_axi_awvalid && m_axi_awready) begin
            if (m_axi_awaddr != FIRST_ADDR + aw_count * STRIDE) begin
                $display("FAIL framebuffer AW[%0d] got=%016x expected=%016x",
                         aw_count, m_axi_awaddr,
                         FIRST_ADDR + aw_count * STRIDE);
                failed <= 1'b1;
            end
            if (m_axi_awlen != 8'd3 || m_axi_awsize != 3'd4 ||
                m_axi_awburst != 2'b01) begin
                $display("FAIL framebuffer AW attributes");
                failed <= 1'b1;
            end
            aw_count <= aw_count + 1;
        end

        if (m_axi_wvalid && m_axi_wready) begin
            if (m_axi_wlast != (w_count[1:0] == 2'd3)) begin
                $display("FAIL framebuffer WLAST beat=%0d value=%0d",
                         w_count, m_axi_wlast);
                failed <= 1'b1;
            end
            if (m_axi_wstrb != 16'hffff) begin
                $display("FAIL framebuffer WSTRB beat=%0d", w_count);
                failed <= 1'b1;
            end
            w_count <= w_count + 1;
        end

        if (cycles > 1000) begin
            $display("FAIL framebuffer writer timeout");
            $finish;
        end
    end

    initial begin
        repeat (4) @(posedge clk);
        resetn = 1'b1;
        @(posedge clk);
        start = 1'b1;
        @(posedge clk);
        start = 1'b0;

        wait (done);
        @(posedge clk);
        if (failed || error || aw_count != 16 || w_count != 64) begin
            $display("FAIL framebuffer writer summary aw=%0d w=%0d error=%0d",
                     aw_count, w_count, error);
            $finish;
        end
        $display("PASS pipelined framebuffer row addressing aw=%0d w=%0d",
                 aw_count, w_count);
        $finish;
    end

endmodule
