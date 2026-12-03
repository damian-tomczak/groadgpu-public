`timescale 1ns / 1ps

module tb_mygpu_vram_present_blit #(
    parameter integer SCALE_FACTOR = 2,
    parameter [15:0] SOURCE_WIDTH = 16'd16,
    parameter [15:0] SOURCE_HEIGHT = 16'd3,
    parameter integer SOURCE_STRIDE = SOURCE_WIDTH * 4 + 16,
    parameter integer DESTINATION_STRIDE = SOURCE_WIDTH * SCALE_FACTOR * 4 + 64,
    parameter integer BURST_BEATS = 8
);
    localparam [63:0] SOURCE_BASE = 64'h0000_0000_9000_0ff0;
    localparam [63:0] DESTINATION_BASE = 64'h0000_0000_c000_0fe0;
    localparam [15:0] DESTINATION_WIDTH = SOURCE_WIDTH * SCALE_FACTOR;
    localparam [15:0] DESTINATION_HEIGHT = SOURCE_HEIGHT * SCALE_FACTOR;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    wire busy;
    wire done;
    wire error;

    wire [3:0] arid;
    wire [63:0] araddr;
    wire [7:0] arlen;
    wire [2:0] arsize;
    wire [1:0] arburst;
    wire arlock;
    wire [3:0] arcache;
    wire [2:0] arprot;
    wire [3:0] arqos;
    wire arvalid;
    wire arready;
    wire [3:0] rid = 4'd0;
    reg [127:0] rdata = 128'd0;
    reg [1:0] rresp = 2'b00;
    reg rlast = 1'b0;
    reg rvalid = 1'b0;
    wire rready;

    wire [3:0] awid;
    wire [63:0] awaddr;
    wire [7:0] awlen;
    wire [2:0] awsize;
    wire [1:0] awburst;
    wire awlock;
    wire [3:0] awcache;
    wire [2:0] awprot;
    wire [3:0] awqos;
    wire awvalid;
    wire awready;
    wire [127:0] wdata;
    wire [15:0] wstrb;
    wire wlast;
    wire wvalid;
    wire wready;
    reg [1:0] bresp = 2'b00;
    reg bvalid = 1'b0;
    wire bready;

    reg read_active = 1'b0;
    reg [63:0] read_addr = 64'd0;
    reg [8:0] read_beats = 9'd0;
    reg write_active = 1'b0;
    reg [63:0] write_addr = 64'd0;
    reg [8:0] write_beats = 9'd0;
    reg [8:0] write_index = 9'd0;
    integer errors = 0;
    integer source_reads = 0;
    integer destination_writes = 0;
    integer destination_flush_reads = 0;
    integer destination_row;
    integer destination_beat;
    integer source_row;
    integer source_beat;
    integer cycle = 0;
    reg [63:0] expected_address;
    reg [127:0] expected_source;
    reg [127:0] expected_expanded;

    always #4 clk = ~clk;

    function [127:0] source_data;
        input [63:0] address;
        begin
            source_data = {
                address[31:0] + 32'd12,
                address[31:0] + 32'd8,
                address[31:0] + 32'd4,
                address[31:0]
            };
        end
    endfunction

    // Deliberately stall independent address and data channels. The memory
    // pattern is address-derived, so complete frames need no RAM allocation.
    assign arready = !read_active && !rvalid && cycle % 7 != 0;
    assign awready = !write_active && !bvalid && cycle % 5 != 0;
    assign wready = write_active && !bvalid && cycle % 3 != 0;

    mygpu_vram_present_blit #(
        .ADDR_WIDTH(64),
        .DATA_WIDTH(128),
        .M_AXI_ID_WIDTH(4),
        .MAX_SOURCE_WIDTH(SOURCE_WIDTH),
        .MAX_SOURCE_HEIGHT(SOURCE_HEIGHT),
        .MAX_DESTINATION_WIDTH(DESTINATION_WIDTH),
        .MAX_DESTINATION_HEIGHT(DESTINATION_HEIGHT),
        .BURST_BEATS(BURST_BEATS),
        .SCALE_FACTOR(SCALE_FACTOR)
    ) dut (
        .clk(clk),
        .resetn(resetn),
        .start(start),
        .source_base_addr(SOURCE_BASE),
        .source_width(SOURCE_WIDTH),
        .source_height(SOURCE_HEIGHT),
        .source_stride_bytes(SOURCE_STRIDE),
        .destination_base_addr(DESTINATION_BASE),
        .destination_width(DESTINATION_WIDTH),
        .destination_height(DESTINATION_HEIGHT),
        .destination_stride_bytes(DESTINATION_STRIDE),
        .busy(busy),
        .done(done),
        .error(error),
        .m_axi_arid(arid),
        .m_axi_araddr(araddr),
        .m_axi_arlen(arlen),
        .m_axi_arsize(arsize),
        .m_axi_arburst(arburst),
        .m_axi_arlock(arlock),
        .m_axi_arcache(arcache),
        .m_axi_arprot(arprot),
        .m_axi_arqos(arqos),
        .m_axi_arvalid(arvalid),
        .m_axi_arready(arready),
        .m_axi_rid(rid),
        .m_axi_rdata(rdata),
        .m_axi_rresp(rresp),
        .m_axi_rlast(rlast),
        .m_axi_rvalid(rvalid),
        .m_axi_rready(rready),
        .m_axi_awid(awid),
        .m_axi_awaddr(awaddr),
        .m_axi_awlen(awlen),
        .m_axi_awsize(awsize),
        .m_axi_awburst(awburst),
        .m_axi_awlock(awlock),
        .m_axi_awcache(awcache),
        .m_axi_awprot(awprot),
        .m_axi_awqos(awqos),
        .m_axi_awvalid(awvalid),
        .m_axi_awready(awready),
        .m_axi_wdata(wdata),
        .m_axi_wstrb(wstrb),
        .m_axi_wlast(wlast),
        .m_axi_wvalid(wvalid),
        .m_axi_wready(wready),
        .m_axi_bresp(bresp),
        .m_axi_bvalid(bvalid),
        .m_axi_bready(bready)
    );

    always @(posedge clk) begin
        cycle <= cycle + 1;
        if (!resetn) begin
            read_active <= 1'b0;
            rvalid <= 1'b0;
            rlast <= 1'b0;
            write_active <= 1'b0;
            bvalid <= 1'b0;
        end else begin
            if (arvalid && arready) begin
                if (araddr[11:0] + ({4'd0, arlen} + 12'd1) * 16 > 4096) begin
                    $display("FAIL read burst crosses 4 KiB at %h", araddr);
                    errors = errors + 1;
                end
                read_active <= 1'b1;
                read_addr <= araddr;
                read_beats <= {1'b0, arlen} + 9'd1;
                if (araddr >= DESTINATION_BASE)
                    destination_flush_reads = destination_flush_reads + 1;
            end
            if (read_active && !rvalid && cycle % 11 != 0) begin
                rdata <= read_addr >= DESTINATION_BASE ?
                    128'd0 : source_data(read_addr);
                rlast <= read_beats == 9'd1;
                rvalid <= 1'b1;
            end else if (rvalid && rready) begin
                if (read_addr < DESTINATION_BASE) begin
                    expected_address = SOURCE_BASE +
                        (source_reads / (SOURCE_WIDTH / 4)) * SOURCE_STRIDE +
                        (source_reads % (SOURCE_WIDTH / 4)) * 16;
                    if (read_addr !== expected_address)
                        $fatal(1, "FAIL source address %h expected %h (padding/skip/duplicate)",
                               read_addr, expected_address);
                    source_reads = source_reads + 1;
                end
                if (read_beats == 9'd1) begin
                    rvalid <= 1'b0;
                    rlast <= 1'b0;
                    read_active <= 1'b0;
                end else begin
                    read_addr <= read_addr + 64'd16;
                    read_beats <= read_beats - 9'd1;
                    rvalid <= 1'b0;
                end
            end

            if (awvalid && awready) begin
                if (awaddr < DESTINATION_BASE) begin
                    $display("FAIL present write did not target scanout");
                    errors = errors + 1;
                end
                if (awaddr[11:0] + ({4'd0, awlen} + 12'd1) * 16 > 4096) begin
                    $display("FAIL write burst crosses 4 KiB at %h", awaddr);
                    errors = errors + 1;
                end
                write_active <= 1'b1;
                write_addr <= awaddr;
                write_beats <= {1'b0, awlen} + 9'd1;
                write_index <= 9'd0;
            end
            if (wvalid && wready) begin
                destination_row =
                    (write_addr - DESTINATION_BASE) / DESTINATION_STRIDE;
                destination_beat =
                    ((write_addr - DESTINATION_BASE) % DESTINATION_STRIDE) /
                    16 + write_index;
                source_row = destination_row / SCALE_FACTOR;
                source_beat = destination_beat / SCALE_FACTOR;
                expected_source = source_data(
                    SOURCE_BASE + source_row * SOURCE_STRIDE +
                    source_beat * 16);
                expected_expanded = SCALE_FACTOR == 1 ? expected_source :
                    destination_beat[0] ?
                    {expected_source[127:96], expected_source[127:96],
                     expected_source[95:64], expected_source[95:64]} :
                    {expected_source[63:32], expected_source[63:32],
                     expected_source[31:0], expected_source[31:0]};
                if (wdata !== expected_expanded) begin
                    $display("FAIL data mismatch row=%0d beat=%0d got=%h expected=%h",
                             destination_row, destination_beat,
                             wdata, expected_expanded);
                    errors = errors + 1;
                end
                if (destination_beat >= DESTINATION_WIDTH / 4 ||
                    destination_row >= DESTINATION_HEIGHT) begin
                    $display("FAIL write entered destination padding");
                    errors = errors + 1;
                end
                if (SCALE_FACTOR == 1 &&
                    (destination_row != destination_writes / (DESTINATION_WIDTH / 4) ||
                     destination_beat != destination_writes % (DESTINATION_WIDTH / 4)))
                    $fatal(1, "FAIL native destination sequence row=%0d beat=%0d count=%0d",
                           destination_row, destination_beat, destination_writes);
                if (wstrb != 16'hffff ||
                    wlast != (write_index + 9'd1 == write_beats)) begin
                    $display("FAIL write sideband mismatch");
                    errors = errors + 1;
                end
                destination_writes = destination_writes + 1;
                if (write_index + 9'd1 == write_beats) begin
                    write_active <= 1'b0;
                    bvalid <= 1'b1;
                end else begin
                    write_index <= write_index + 9'd1;
                end
            end
            if (bvalid && bready)
                bvalid <= 1'b0;
        end
    end

    initial begin
        repeat (5) @(posedge clk);
        resetn <= 1'b1;
        repeat (2) @(posedge clk);
        start <= 1'b1;
        @(posedge clk);
        start <= 1'b0;

        fork : wait_or_timeout
            begin
                wait (done);
            end
            begin
                repeat (SOURCE_WIDTH / 4 * SOURCE_HEIGHT *
                        (16 + SCALE_FACTOR * SCALE_FACTOR * 4) + 20000)
                    @(posedge clk);
                $display("FAIL timeout");
                $finish;
            end
        join_any
        disable wait_or_timeout;
        #1;
        if (error || errors != 0 ||
            source_reads != SOURCE_WIDTH / 4 * SOURCE_HEIGHT ||
            destination_writes !=
                DESTINATION_WIDTH / 4 * DESTINATION_HEIGHT ||
            destination_flush_reads != 1) begin
            $display("FAIL error=%0d checks=%0d reads=%0d writes=%0d flush=%0d",
                     error, errors, source_reads, destination_writes,
                     destination_flush_reads);
            $finish;
        end
        $display("PASS VRAM present scaled %0dx%0d to %0dx%0d and flushed DDR writes",
                 SOURCE_WIDTH, SOURCE_HEIGHT,
                 DESTINATION_WIDTH, DESTINATION_HEIGHT);
        $finish;
    end

endmodule
