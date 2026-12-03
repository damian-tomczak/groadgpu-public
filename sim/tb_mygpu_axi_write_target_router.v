`timescale 1ns / 1ps

module tb_mygpu_axi_write_target_router;
    reg clk = 1'b0;
    reg resetn = 1'b0;

    reg [3:0] s_awid = 4'd0;
    reg [63:0] s_awaddr = 64'd0;
    reg [7:0] s_awlen = 8'd0;
    reg [2:0] s_awsize = 3'd4;
    reg [1:0] s_awburst = 2'b01;
    reg s_awlock = 1'b0;
    reg [3:0] s_awcache = 4'd0;
    reg [2:0] s_awprot = 3'd0;
    reg [3:0] s_awqos = 4'd0;
    reg s_awvalid = 1'b0;
    wire s_awready;

    reg [127:0] s_wdata = 128'd0;
    reg [15:0] s_wstrb = 16'hffff;
    reg s_wlast = 1'b0;
    reg s_wvalid = 1'b0;
    wire s_wready;

    wire [3:0] s_bid;
    wire [1:0] s_bresp;
    wire s_bvalid;
    reg s_bready = 1'b1;

    reg [3:0] s_arid = 4'd0;
    reg [63:0] s_araddr = 64'd0;
    reg [7:0] s_arlen = 8'd0;
    reg [2:0] s_arsize = 3'd4;
    reg [1:0] s_arburst = 2'b01;
    reg s_arlock = 1'b0;
    reg [3:0] s_arcache = 4'd0;
    reg [2:0] s_arprot = 3'd0;
    reg [3:0] s_arqos = 4'd0;
    reg s_arvalid = 1'b0;
    wire s_arready;
    wire [3:0] s_rid;
    wire [127:0] s_rdata;
    wire [1:0] s_rresp;
    wire s_rlast;
    wire s_rvalid;
    reg s_rready = 1'b1;

    wire [3:0] ddr_awid;
    wire [63:0] ddr_awaddr;
    wire [7:0] ddr_awlen;
    wire [2:0] ddr_awsize;
    wire [1:0] ddr_awburst;
    wire ddr_awlock;
    wire [3:0] ddr_awcache;
    wire [2:0] ddr_awprot;
    wire [3:0] ddr_awqos;
    wire ddr_awvalid;
    reg ddr_awready = 1'b1;
    wire [127:0] ddr_wdata;
    wire [15:0] ddr_wstrb;
    wire ddr_wlast;
    wire ddr_wvalid;
    reg ddr_wready = 1'b1;
    reg [3:0] ddr_bid = 4'd0;
    reg [1:0] ddr_bresp = 2'b00;
    reg ddr_bvalid = 1'b0;
    wire ddr_bready;
    wire [3:0] ddr_arid;
    wire [63:0] ddr_araddr;
    wire [7:0] ddr_arlen;
    wire [2:0] ddr_arsize;
    wire [1:0] ddr_arburst;
    wire ddr_arlock;
    wire [3:0] ddr_arcache;
    wire [2:0] ddr_arprot;
    wire [3:0] ddr_arqos;
    wire ddr_arvalid;
    reg ddr_arready = 1'b1;
    reg [3:0] ddr_rid = 4'd0;
    reg [127:0] ddr_rdata = 128'd0;
    reg [1:0] ddr_rresp = 2'b00;
    reg ddr_rlast = 1'b0;
    reg ddr_rvalid = 1'b0;
    wire ddr_rready;

    wire [3:0] host_awid;
    wire [63:0] host_awaddr;
    wire [7:0] host_awlen;
    wire [2:0] host_awsize;
    wire [1:0] host_awburst;
    wire host_awlock;
    wire [3:0] host_awcache;
    wire [2:0] host_awprot;
    wire [3:0] host_awqos;
    wire host_awvalid;
    reg host_awready = 1'b1;
    wire [127:0] host_wdata;
    wire [15:0] host_wstrb;
    wire host_wlast;
    wire host_wvalid;
    reg host_wready = 1'b1;
    reg [3:0] host_bid = 4'd0;
    reg [1:0] host_bresp = 2'b00;
    reg host_bvalid = 1'b0;
    wire host_bready;
    wire [3:0] host_arid;
    wire [63:0] host_araddr;
    wire [7:0] host_arlen;
    wire [2:0] host_arsize;
    wire [1:0] host_arburst;
    wire host_arlock;
    wire [3:0] host_arcache;
    wire [2:0] host_arprot;
    wire [3:0] host_arqos;
    wire host_arvalid;
    reg host_arready = 1'b1;
    reg [3:0] host_rid = 4'd0;
    reg [127:0] host_rdata = 128'd0;
    reg [1:0] host_rresp = 2'b00;
    reg host_rlast = 1'b0;
    reg host_rvalid = 1'b0;
    wire host_rready;

    always #5 clk = ~clk;

    mygpu_axi_write_target_router #(
        .ADDR_WIDTH(64),
        .DATA_WIDTH(128),
        .ID_WIDTH(4),
        .ROUTE_DEPTH(4)
    ) dut (
        .clk(clk), .resetn(resetn),
        .s_axi_awid(s_awid), .s_axi_awaddr(s_awaddr),
        .s_axi_awlen(s_awlen), .s_axi_awsize(s_awsize),
        .s_axi_awburst(s_awburst), .s_axi_awlock(s_awlock),
        .s_axi_awcache(s_awcache), .s_axi_awprot(s_awprot),
        .s_axi_awqos(s_awqos), .s_axi_awvalid(s_awvalid),
        .s_axi_awready(s_awready),
        .s_axi_wdata(s_wdata), .s_axi_wstrb(s_wstrb),
        .s_axi_wlast(s_wlast), .s_axi_wvalid(s_wvalid),
        .s_axi_wready(s_wready),
        .s_axi_bid(s_bid), .s_axi_bresp(s_bresp),
        .s_axi_bvalid(s_bvalid), .s_axi_bready(s_bready),
        .s_axi_arid(s_arid), .s_axi_araddr(s_araddr),
        .s_axi_arlen(s_arlen), .s_axi_arsize(s_arsize),
        .s_axi_arburst(s_arburst), .s_axi_arlock(s_arlock),
        .s_axi_arcache(s_arcache), .s_axi_arprot(s_arprot),
        .s_axi_arqos(s_arqos), .s_axi_arvalid(s_arvalid),
        .s_axi_arready(s_arready),
        .s_axi_rid(s_rid), .s_axi_rdata(s_rdata),
        .s_axi_rresp(s_rresp), .s_axi_rlast(s_rlast),
        .s_axi_rvalid(s_rvalid), .s_axi_rready(s_rready),
        .ddr_axi_awid(ddr_awid), .ddr_axi_awaddr(ddr_awaddr),
        .ddr_axi_awlen(ddr_awlen), .ddr_axi_awsize(ddr_awsize),
        .ddr_axi_awburst(ddr_awburst), .ddr_axi_awlock(ddr_awlock),
        .ddr_axi_awcache(ddr_awcache), .ddr_axi_awprot(ddr_awprot),
        .ddr_axi_awqos(ddr_awqos), .ddr_axi_awvalid(ddr_awvalid),
        .ddr_axi_awready(ddr_awready),
        .ddr_axi_wdata(ddr_wdata), .ddr_axi_wstrb(ddr_wstrb),
        .ddr_axi_wlast(ddr_wlast), .ddr_axi_wvalid(ddr_wvalid),
        .ddr_axi_wready(ddr_wready),
        .ddr_axi_bid(ddr_bid), .ddr_axi_bresp(ddr_bresp),
        .ddr_axi_bvalid(ddr_bvalid), .ddr_axi_bready(ddr_bready),
        .ddr_axi_arid(ddr_arid), .ddr_axi_araddr(ddr_araddr),
        .ddr_axi_arlen(ddr_arlen), .ddr_axi_arsize(ddr_arsize),
        .ddr_axi_arburst(ddr_arburst), .ddr_axi_arlock(ddr_arlock),
        .ddr_axi_arcache(ddr_arcache), .ddr_axi_arprot(ddr_arprot),
        .ddr_axi_arqos(ddr_arqos), .ddr_axi_arvalid(ddr_arvalid),
        .ddr_axi_arready(ddr_arready),
        .ddr_axi_rid(ddr_rid), .ddr_axi_rdata(ddr_rdata),
        .ddr_axi_rresp(ddr_rresp), .ddr_axi_rlast(ddr_rlast),
        .ddr_axi_rvalid(ddr_rvalid), .ddr_axi_rready(ddr_rready),
        .host_axi_awid(host_awid), .host_axi_awaddr(host_awaddr),
        .host_axi_awlen(host_awlen), .host_axi_awsize(host_awsize),
        .host_axi_awburst(host_awburst), .host_axi_awlock(host_awlock),
        .host_axi_awcache(host_awcache), .host_axi_awprot(host_awprot),
        .host_axi_awqos(host_awqos), .host_axi_awvalid(host_awvalid),
        .host_axi_awready(host_awready),
        .host_axi_wdata(host_wdata), .host_axi_wstrb(host_wstrb),
        .host_axi_wlast(host_wlast), .host_axi_wvalid(host_wvalid),
        .host_axi_wready(host_wready),
        .host_axi_bid(host_bid), .host_axi_bresp(host_bresp),
        .host_axi_bvalid(host_bvalid), .host_axi_bready(host_bready),
        .host_axi_arid(host_arid), .host_axi_araddr(host_araddr),
        .host_axi_arlen(host_arlen), .host_axi_arsize(host_arsize),
        .host_axi_arburst(host_arburst), .host_axi_arlock(host_arlock),
        .host_axi_arcache(host_arcache), .host_axi_arprot(host_arprot),
        .host_axi_arqos(host_arqos), .host_axi_arvalid(host_arvalid),
        .host_axi_arready(host_arready),
        .host_axi_rid(host_rid), .host_axi_rdata(host_rdata),
        .host_axi_rresp(host_rresp), .host_axi_rlast(host_rlast),
        .host_axi_rvalid(host_rvalid), .host_axi_rready(host_rready)
    );

    task fail;
        input [8*96-1:0] message;
        begin
            $display("FAIL %0s", message);
            $finish;
        end
    endtask

    task send_ar;
        input [63:0] address;
        input [3:0] id;
        input [7:0] len;
        input expected_host;
        begin
            @(negedge clk);
            s_araddr = address;
            s_arid = id;
            s_arlen = len;
            s_arvalid = 1'b1;
            #1;
            if (!s_arready)
                fail("source AR was not accepted");
            if (expected_host) begin
                if (!host_arvalid || ddr_arvalid ||
                    host_araddr != {1'b0, address[62:0]} ||
                    host_arid != id || host_arlen != len)
                    fail("host AR route or bit63 stripping is wrong");
            end else begin
                if (!ddr_arvalid || host_arvalid ||
                    ddr_araddr != address || ddr_arid != id ||
                    ddr_arlen != len)
                    fail("DDR AR route is wrong");
            end
            @(posedge clk);
            #1;
            @(negedge clk);
            s_arvalid = 1'b0;
        end
    endtask

    task send_aw;
        input [63:0] address;
        input [3:0] id;
        input [7:0] len;
        input expected_host;
        begin
            @(negedge clk);
            s_awaddr = address;
            s_awid = id;
            s_awlen = len;
            s_awvalid = 1'b1;
            #1;
            if (!s_awready)
                fail("source AW was not accepted");
            if (expected_host) begin
                if (!host_awvalid || ddr_awvalid ||
                    host_awaddr != {1'b0, address[62:0]} ||
                    host_awid != id || host_awlen != len)
                    fail("host AW route or bit63 stripping is wrong");
            end else begin
                if (!ddr_awvalid || host_awvalid || ddr_awaddr != address ||
                    ddr_awid != id || ddr_awlen != len)
                    fail("DDR AW route is wrong");
            end
            @(posedge clk);
            #1;
            @(negedge clk);
            s_awvalid = 1'b0;
        end
    endtask

    task send_w;
        input [127:0] data;
        input last;
        input expected_host;
        begin
            @(negedge clk);
            s_wdata = data;
            s_wlast = last;
            s_wvalid = 1'b1;
            #1;
            if (!s_wready)
                fail("source W was not accepted");
            if (expected_host) begin
                if (!host_wvalid || ddr_wvalid || host_wdata != data ||
                    host_wlast != last)
                    fail("host W route is wrong");
            end else begin
                if (!ddr_wvalid || host_wvalid || ddr_wdata != data ||
                    ddr_wlast != last)
                    fail("DDR W route is wrong");
            end
            @(posedge clk);
            #1;
            @(negedge clk);
            s_wvalid = 1'b0;
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        @(negedge clk);
        resetn = 1'b1;

        send_aw(64'h0000_0000_8000_1000, 4'h3, 8'd1, 1'b0);
        send_aw(64'h8000_0001_2345_6000, 4'h9, 8'd0, 1'b1);

        send_w(128'h1111, 1'b0, 1'b0);
        send_w(128'h2222, 1'b1, 1'b0);
        send_w(128'h3333, 1'b1, 1'b1);

        @(negedge clk);
        host_bid = 4'h9;
        host_bvalid = 1'b1;
        #1;
        if (s_bvalid || host_bready)
            fail("later host B response bypassed the earlier DDR response");

        @(negedge clk);
        ddr_bid = 4'h3;
        ddr_bvalid = 1'b1;
        #1;
        if (!s_bvalid || !ddr_bready || host_bready || s_bid != 4'h3)
            fail("DDR B response was not returned first");
        @(posedge clk);
        #1;
        if (!s_bvalid || !host_bready || ddr_bready || s_bid != 4'h9)
            fail("queued host B response was not released");
        @(negedge clk);
        ddr_bvalid = 1'b0;
        @(posedge clk);
        @(negedge clk);
        host_bvalid = 1'b0;
        #1;
        if (s_bvalid)
            fail("source B remained asserted after both responses");

        send_ar(64'h0000_0000_8000_2000, 4'h2, 8'd0, 1'b0);
        send_ar(64'h8000_0001_1111_0000, 4'h7, 8'd0, 1'b1);

        @(negedge clk);
        ddr_rid = 4'h2;
        ddr_rdata = 128'hdddd;
        ddr_rlast = 1'b1;
        ddr_rvalid = 1'b1;
        host_rid = 4'h7;
        host_rdata = 128'h7777;
        host_rlast = 1'b1;
        host_rvalid = 1'b1;
        #1;
        if (!s_rvalid || !ddr_rready || host_rready ||
            s_rid != 4'h2 || s_rdata != 128'hdddd)
            fail("parallel R arbitration did not return DDR first");
        @(posedge clk);
        #1;
        if (!s_rvalid || ddr_rready || !host_rready ||
            s_rid != 4'h7 || s_rdata != 128'h7777)
            fail("parallel R arbitration did not return host second");
        @(negedge clk);
        ddr_rvalid = 1'b0;
        host_rvalid = 1'b0;

        send_ar(64'h8000_0001_2222_0000, 4'h5, 8'd0, 1'b1);
        @(negedge clk);
        s_araddr = 64'h0000_0000_8000_3000;
        s_arid = 4'h5;
        s_arvalid = 1'b1;
        #1;
        if (s_arready || ddr_arvalid || host_arvalid)
            fail("same AXI ID changed target before prior RLAST");
        s_arvalid = 1'b0;

        host_rid = 4'h5;
        host_rdata = 128'h5555;
        host_rlast = 1'b1;
        host_rvalid = 1'b1;
        #1;
        if (!s_rvalid || !host_rready || s_rid != 4'h5)
            fail("host response for blocked-ID test was not returned");
        @(posedge clk);
        @(negedge clk);
        host_rvalid = 1'b0;
        send_ar(64'h0000_0000_8000_3000, 4'h5, 8'd0, 1'b0);

        $display("PASS AXI target router preserves DDR/host read and write routing");
        $finish;
    end
endmodule
