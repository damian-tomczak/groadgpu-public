`timescale 1ns / 1ps

module tb_mygpu_framebuffer_clear;
    localparam [63:0] TARGET_BASE = 64'h0000_0000_9000_0000;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    reg [31:0] clear_color = 32'hff12_3456;
    reg [63:0] target_base_addr = TARGET_BASE;
    reg [15:0] framebuffer_width = 16'd16;
    reg [15:0] framebuffer_height = 16'd16;
    reg [31:0] framebuffer_stride_bytes = 32'd64;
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
    reg m_axi_bvalid = 1'b0;
    wire m_axi_bready;
    wire [31:0] debug_bursts;
    wire [31:0] debug_beats;
    wire [31:0] debug_aw_stall_cycles;
    wire [31:0] debug_w_stall_cycles;
    wire [1:0] debug_last_bresp;

    integer aw_count = 0;
    integer w_count = 0;
    integer timeout_cycles;
    integer aw_before_invalid;
    reg failed = 1'b0;

    always #4 clk = ~clk;

    mygpu_framebuffer_clear #(
        .FB_WIDTH(32),
        .FB_HEIGHT(32),
        .FB_STRIDE_BYTES(128)
    ) dut (
        .clk(clk),
        .resetn(resetn),
        .start(start),
        .clear_color(clear_color),
        .target_base_addr(target_base_addr),
        .framebuffer_width(framebuffer_width),
        .framebuffer_height(framebuffer_height),
        .framebuffer_stride_bytes(framebuffer_stride_bytes),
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
        .debug_bursts(debug_bursts),
        .debug_beats(debug_beats),
        .debug_aw_stall_cycles(debug_aw_stall_cycles),
        .debug_w_stall_cycles(debug_w_stall_cycles),
        .debug_last_bresp(debug_last_bresp)
    );

    always @(posedge clk) begin
        if (!resetn) begin
            m_axi_bvalid <= 1'b0;
        end else begin
            if (m_axi_bvalid && m_axi_bready)
                m_axi_bvalid <= 1'b0;
            if (m_axi_wvalid && m_axi_wready && m_axi_wlast)
                m_axi_bvalid <= 1'b1;
        end

        if (m_axi_awvalid && m_axi_awready) begin
            if (m_axi_awaddr != TARGET_BASE + aw_count * 64) begin
                $display("FAIL clear AW[%0d] got=%016x expected=%016x",
                         aw_count, m_axi_awaddr,
                         TARGET_BASE + aw_count * 64);
                failed <= 1'b1;
            end
            if (m_axi_awlen != 8'd3 || m_axi_awsize != 3'd4 ||
                m_axi_awburst != 2'b01) begin
                $display("FAIL clear AW attributes");
                failed <= 1'b1;
            end
            aw_count <= aw_count + 1;
        end

        if (m_axi_wvalid && m_axi_wready) begin
            if (m_axi_wdata != {4{clear_color}} ||
                m_axi_wstrb != 16'hffff) begin
                $display("FAIL clear W payload beat=%0d", w_count);
                failed <= 1'b1;
            end
            w_count <= w_count + 1;
        end
    end

    task pulse_start;
        input [63:0] base_addr;
        input [15:0] width;
        input [15:0] height;
        input [31:0] stride;
        begin
            @(negedge clk);
            target_base_addr = base_addr;
            framebuffer_width = width;
            framebuffer_height = height;
            framebuffer_stride_bytes = stride;
            start = 1'b1;
            @(negedge clk);
            start = 1'b0;
        end
    endtask

    task wait_for_done;
        begin
            timeout_cycles = 0;
            while (!done && timeout_cycles < 1000) begin
                @(posedge clk);
                #1;
                timeout_cycles = timeout_cycles + 1;
            end
            if (!done) begin
                $display("FAIL framebuffer clear timeout");
                failed = 1'b1;
            end
        end
    endtask

    task expect_invalid;
        input [63:0] base_addr;
        input [15:0] width;
        input [15:0] height;
        input [31:0] stride;
        begin
            aw_before_invalid = aw_count;
            pulse_start(base_addr, width, height, stride);
            wait_for_done;
            if (!error || aw_count != aw_before_invalid) begin
                $display("FAIL invalid clear accepted base=%016x width=%0d height=%0d stride=%0d",
                         base_addr, width, height, stride);
                failed = 1'b1;
            end
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        resetn = 1'b1;

        pulse_start(TARGET_BASE, 16'd16, 16'd16, 32'd64);
        wait_for_done;
        if (error || aw_count != 16 || w_count != 64 ||
            debug_bursts != 32'd16 || debug_beats != 32'd64) begin
            $display("FAIL valid clear summary aw=%0d w=%0d error=%0d bursts=%0d beats=%0d",
                     aw_count, w_count, error, debug_bursts, debug_beats);
            failed = 1'b1;
        end

        expect_invalid(TARGET_BASE, 16'd12, 16'd16, 32'd64);
        expect_invalid(TARGET_BASE, 16'd16, 16'd16, 32'd32);
        expect_invalid(TARGET_BASE + 64'd4, 16'd16, 16'd16, 32'd64);

        if (failed) begin
            $display("FAIL registered framebuffer clear configuration validation");
            $finish;
        end
        $display("PASS registered framebuffer clear configuration validation");
        $finish;
    end

endmodule
