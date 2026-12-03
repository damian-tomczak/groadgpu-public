`timescale 1ns / 1ps

// Drive the same aligned 32-bit user-BAR accesses as groad_light_execute,
// through the Fury raster core, the control CDC FIFOs and the actual light unit.
module tb_mygpu_light_axil_cdc;
    localparam [63:0] BAR = 64'h1_0000;
    localparam [63:0] OPERANDS = BAR + 'h800;
    localparam [63:0] BEGIN_REQ = BAR + 'h180, SUBMIT = BAR + 'h190;
    localparam [63:0] ID = BAR + 'h1f0, COMPLETE = BAR + 'h1f4;
    localparam [63:0] COLOR = BAR + 'h1f8, STATUS = BAR + 'h1fc;
    reg axi_clk = 0, gpu_clk = 0, tmu_clk = 0;
    always #2 axi_clk = ~axi_clk;
    always #1.250 gpu_clk = ~gpu_clk;
    always #1.042 tmu_clk = ~tmu_clk;
    reg axi_resetn = 0, gpu_resetn = 0, tmu_resetn = 0;

    reg [63:0] awaddr = 0, araddr = 0;
    reg [127:0] wdata = 0;
    reg [15:0] wstrb = 0;
    reg awvalid = 0, wvalid = 0, arvalid = 0;
    reg bready = 0, rready = 0, align_beat = 0;
    wire awready, wready, bvalid, arready, rvalid, rlast;
    wire [1:0] bresp, rresp;
    wire [5:0] bid, rid;
    wire [127:0] rdata;
    wire ddr_awvalid, ddr_arvalid, ddr_wvalid;

    mygpu_raster_core #(.FURY_PROFILE(1), .GPU_CLOCK_HZ(400000000),
                        .TMU_CLOCK_HZ(480000000)) dut (
        .s_axi_aclk(axi_clk), .s_axi_aresetn(axi_resetn),
        .gpu_clk(gpu_clk), .gpu_resetn(gpu_resetn),
        .tmu_clk(tmu_clk), .tmu_resetn(tmu_resetn),
        .s_axi_awid(6'd23), .s_axi_awaddr(awaddr), .s_axi_awlen(8'd0),
        .s_axi_awsize(align_beat ? 3'd4 : 3'd2), .s_axi_awburst(2'd1),
        .s_axi_awlock(1'b0), .s_axi_awcache(4'd0), .s_axi_awprot(3'd0),
        .s_axi_awqos(4'd0), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wlast(1'b1),
        .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bid(bid), .s_axi_bresp(bresp), .s_axi_bvalid(bvalid),
        .s_axi_bready(bready),
        .s_axi_arid(6'd37), .s_axi_araddr(araddr), .s_axi_arlen(8'd0),
        .s_axi_arsize(align_beat ? 3'd4 : 3'd2), .s_axi_arburst(2'd1),
        .s_axi_arlock(1'b0), .s_axi_arcache(4'd0), .s_axi_arprot(3'd0),
        .s_axi_arqos(4'd0), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rlast(rlast),
        .s_axi_rid(rid), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .m_axi_awvalid(ddr_awvalid), .m_axi_arvalid(ddr_arvalid),
        .m_axi_wvalid(ddr_wvalid),
        .m_axi_awready(1'b0), .m_axi_wready(1'b0),
        .m_axi_bid(4'd0), .m_axi_bresp(2'd0), .m_axi_bvalid(1'b0),
        .m_axi_arready(1'b0), .m_axi_rid(4'd0), .m_axi_rdata(128'd0),
        .m_axi_rresp(2'd0), .m_axi_rlast(1'b0), .m_axi_rvalid(1'b0)
    );

    task automatic write32(input reg [63:0] address, input reg [31:0] value);
        reg [1:0] lane;
        begin
            lane = address[3:2];
            @(negedge axi_clk);
            awaddr = align_beat ? {address[63:4], 4'b0} : address;
            awvalid = 1;
            do @(posedge axi_clk); while (!awready);
            @(negedge axi_clk);
            awvalid = 0;
            wvalid = 1;
            wstrb = 16'h000f << (4 * lane);
            wdata = {4{32'hdeadbeef}};
            wdata[32 * lane +: 32] = value;
            do @(posedge axi_clk); while (!wready);
            @(negedge axi_clk);
            wvalid = 0;
            bready = 1;
            do @(posedge axi_clk); while (!bvalid);
            if (bid !== 6'd23 || bresp !== 2'b00)
                $fatal(1, "AXI B id/status at %h: %h/%h", address, bid, bresp);
            @(negedge axi_clk);
            bready = 0;
        end
    endtask

    task automatic read32(input reg [63:0] address, output reg [31:0] value);
        begin
            @(negedge axi_clk);
            araddr = align_beat ? {address[63:4], 4'b0} : address;
            arvalid = 1;
            do @(posedge axi_clk); while (!arready);
            @(negedge axi_clk);
            arvalid = 0;
            repeat (2) @(negedge axi_clk);
            rready = 1;
            do @(posedge axi_clk); while (!rvalid);
            if (rid !== 6'd37 || rresp !== 2'b00 || rlast !== 1'b1)
                $fatal(1, "AXI R id/status at %h: %h/%h/%h", address, rid, rresp, rlast);
            value = rdata[32 * address[3:2] +: 32];
            @(negedge axi_clk);
            rready = 0;
        end
    endtask

    task automatic expect32(input reg [63:0] address, input reg [31:0] expected);
        reg [31:0] value;
        begin
            read32(address, value);
            if (value !== expected)
                $fatal(1, "MMIO %h got %h expected %h", address, value, expected);
        end
    endtask

    task automatic wait_result(input reg [30:0] token, input reg [31:0] expected);
        reg [31:0] complete;
        begin
            do read32(COMPLETE, complete); while (complete !== {1'b0, token});
            expect32(STATUS, {1'b0, token});
            expect32(COLOR, expected);
        end
    endtask

    reg [31:0] data_word;
    integer i;
    initial begin
        repeat (6) @(negedge axi_clk);
        axi_resetn = 1;
        repeat (4) @(negedge gpu_clk);
        gpu_resetn = 1;
        repeat (2) @(negedge tmu_clk);
        tmu_resetn = 1;
        repeat (10) @(negedge axi_clk);
        expect32(ID, 32'h4c495431);
        expect32(COMPLETE, 0);
        expect32(BAR + 'h1e0, 4); // operational lane-count register

        // Four distinct byte lanes. Only material emission and alpha contribute.
        write32(BEGIN_REQ, 1);
        for (i = 0; i < 24; i = i + 1) begin
            case (i)
                13: data_word = 49152;
                20: data_word = 32768;
                21: data_word = 16384;
                22: data_word = 65536;
                default: data_word = 0;
            endcase
            write32(OPERANDS + 4*i, data_word);
        end
        write32(SUBMIT, 24);
        wait_result(1, 32'hbf8040ff);

        // Aligned wide AXI beat after width conversion. KMD skips disabled
        // light records and writes only the 21 defined words of enabled light7.
        align_beat = 1;
        write32(BEGIN_REQ, 2);
        for (i = 0; i < 24; i = i + 1) begin
            case (i)
                0: data_word = 'h80;
                6, 10, 11, 12, 13: data_word = 65536;
                default: data_word = 0;
            endcase
            write32(OPERANDS + 4*i, data_word);
        end
        for (i = 0; i < 21; i = i + 1) begin
            case (i)
                2, 8, 18: data_word = 65536;
                7: data_word = 16384;
                9: data_word = 32768;
                16: data_word = -65536;
                default: data_word = 0;
            endcase
            write32(OPERANDS + 4*(32 + 7*24 + i), data_word);
        end
        write32(SUBMIT, 45);
        wait_result(2, 32'hff40ff80);
        expect32(BAR + 'h1e0, 4);
        $display("PASS lighting through Fury raster core AXI/CDC: narrow and upsized dword accesses, sparse light7, both ARGB results, no DDR traffic");
        $finish;
    end

    always @(posedge gpu_clk)
        if (gpu_resetn && (ddr_awvalid || ddr_arvalid || ddr_wvalid))
            $fatal(1, "lighting issued a DDR transaction");

    initial begin
        repeat (100000) @(posedge gpu_clk);
        $fatal(1, "lighting AXI/CDC watchdog");
    end
endmodule
