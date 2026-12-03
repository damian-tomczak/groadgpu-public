`timescale 1ns / 1ps

// Submit command buffers through the control BAR. The external DDR slave
// stalls AR and inserts R bubbles carrying a different size from the response.
module tb_mygpu_command_length;
    localparam [63:0] BASE = 64'h8000_0000;
    localparam [63:0] BAR = 64'h0001_0000;
    localparam [31:0] COLOR = 32'hff25_89ab;
    reg clk = 0, resetn = 0;
    always #4 clk = ~clk;

    reg [63:0] awaddr = 0;
    reg [127:0] wdata = 0;
    reg awvalid = 0, wvalid = 0, bready = 0;
    wire awready, wready, bvalid;
    wire [1:0] bresp;
    wire [63:0] araddr;
    wire [7:0] arlen;
    wire arvalid, rready;
    reg arready = 0, rvalid = 0;
    reg [127:0] rdata = 0;
    reg [1:0] rresp = 0;
    integer cases = 0, decisions = 0;

    mygpu_raster_core #(.FURY_PROFILE(1)) dut (
        .s_axi_aclk(clk), .s_axi_aresetn(resetn), .gpu_clk(clk), .gpu_resetn(resetn),
        .tmu_clk(clk), .tmu_resetn(resetn),
        .s_axi_awid(6'd0), .s_axi_awaddr(awaddr), .s_axi_awlen(8'd0),
        .s_axi_awsize(3'd4), .s_axi_awburst(2'd1), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(16'h000f), .s_axi_wlast(1'b1),
        .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bready(bready), .s_axi_bvalid(bvalid), .s_axi_bresp(bresp),
        .s_axi_arvalid(1'b0), .s_axi_rready(1'b0),
        .m_axi_arready(arready), .m_axi_arvalid(arvalid), .m_axi_araddr(araddr), .m_axi_arlen(arlen),
        .m_axi_rid(4'd0), .m_axi_rdata(rdata), .m_axi_rresp(rresp),
        .m_axi_rlast(1'b1), .m_axi_rvalid(rvalid), .m_axi_rready(rready),
        .m_axi_awready(1'b0), .m_axi_wready(1'b0), .m_axi_bvalid(1'b0),
        .m_axi_bid(4'd0), .m_axi_bresp(2'd0)
    );

    task automatic write_csr(input integer offset, input reg [31:0] value);
        @(negedge clk);
        awaddr = BAR + offset; awvalid = 1;
        do @(posedge clk); while (!awready);
        @(negedge clk); awvalid = 0; wvalid = 1; wdata = {96'd0,value};
        do @(posedge clk); while (!wready);
        @(negedge clk); wvalid = 0; bready = 1;
        do @(posedge clk); while (!bvalid);
        if (bresp !== 0) $fatal(1,"BAR write failed at %h",awaddr);
        @(negedge clk); bready = 0;
    endtask

    task automatic reply(input integer offset, input reg [127:0] payload, input reg [1:0] resp = 0);
        wait (arvalid);
        repeat (2) begin
            @(negedge clk);
            if ({arvalid,arlen,araddr} !== {1'b1,8'd0,BASE + 64'(offset)})
                $fatal(1,"wrong or unstable DDR AR at offset %0d: %h",offset,araddr);
        end
        arready = 1;
        @(negedge clk); arready = 0;
        // Poison all fields while RVALID=0, including the 16/32 selector.
        rdata = ~payload; rresp = ~resp;
        repeat (3) @(negedge clk);
        rdata = payload; rresp = resp; rvalid = 1;
        do @(posedge clk); while (!rready);
        @(negedge clk); rvalid = 0; rdata = ~payload; rresp = ~resp;
    endtask

    task automatic start_buffer(input reg [31:0] size);
        write_csr('he0, size);
        write_csr('h40, 1);
        reply(0, {32'd0,size,dut.CMD_ABI_VERSION,dut.CMD_MAGIC});
    endtask

    task automatic expect_fault(input reg [4:0] code, input reg [31:0] clear_color);
        wait (dut.render_done);
        @(negedge clk);
        if (dut.render_fault_syndrome[27:18] !== {1'b1,4'd2,code} ||
            dut.render_error !== 1'b1 || dut.hw_clear_color !== clear_color || arvalid !== 1'b0)
            $fatal(1,"expected command fault %0d, color %h; syndrome=%h color=%h ARVALID=%b",
                   code,clear_color,dut.render_fault_syndrome,dut.hw_clear_color,arvalid);
        cases++;
    endtask

    // Sample the original command at the parser's accepted AXI R transfer.
    // Every decision must reach its successor after exactly one DECIDE cycle.
    reg [5:0] expected_state;
    always @(posedge clk) begin
        if (dut.gpu_resetn_local && dut.cmd_fetch_r_active) begin
            if (dut.routed_m_axi_rresp != 0 ||
                !(dut.routed_m_axi_rdata[63:32] inside {32'd16,32'd32}) ||
                dut.routed_m_axi_rdata[63:32] > dut.cmd_bytes_remaining)
                expected_state = dut.RST_DONE;
            else if (dut.routed_m_axi_rdata[31:0] == dut.CMD_END)
                expected_state = dut.RST_CMD_ADVANCE;
            else if (dut.routed_m_axi_rdata[63:32] == 32)
                expected_state = dut.RST_CMD_FETCH2_AR;
            else if (dut.routed_m_axi_rdata[31:0] inside {dut.CMD_FENCE,dut.CMD_CLEAR_COLOR})
                expected_state = dut.RST_CMD_ADVANCE;
            else
                expected_state = dut.RST_DONE;
            #1;
            if (dut.render_state !== dut.RST_CMD_FETCH_DECIDE)
                $fatal(1,"first R handshake did not enter DECIDE");
            @(posedge clk); #1;
            if (resetn && dut.render_state !== expected_state)
                $fatal(1,"parser decision state=%0d expected=%0d",dut.render_state,expected_state);
            decisions++;
        end
    end

    task automatic bad_header(input reg [31:0] opcode, input reg [31:0] size,
                              input reg [1:0] response = 0, input integer remaining = 32);
        start_buffer(16 + remaining);
        reply(16,{32'd0,~COLOR,size,opcode},response);
        expect_fault(3,dut.DEFAULT_CLEAR);
    endtask

    task automatic configure_core;
        repeat (6) @(negedge clk);
        resetn = 1;
        repeat (10) @(negedge clk);
        write_csr('ha0, 2);
        write_csr('hc0, BASE[31:0]);
        write_csr('hd0, BASE[63:32]);
    endtask

    initial begin
        configure_core();

        // Reset immediately after accepting a long first beat; start again
        // with 16 B to detect stale length or command effects on the new job.
        start_buffer(48);
        reply(16,{64'd0,32'd32,dut.CMD_FENCE});
        wait (dut.render_state == dut.RST_CMD_FETCH_DECIDE);
        @(negedge clk); resetn = 0;
        configure_core();

        start_buffer(112);
        reply(16,{32'd0,COLOR,32'd16,dut.CMD_CLEAR_COLOR});
        reply(32,{64'd0,32'd32,dut.CMD_FENCE});
        reply(48,128'h1234);
        reply(64,{64'd0,32'd16,dut.CMD_FENCE});
        reply(80,{64'd0,32'd32,dut.CMD_END});
        // No framebuffer or present target was bound. This downstream fault
        // establishes that END terminated the command stream without reading +96.
        expect_fault(9,COLOR);
        start_buffer(32);
        reply(16,{64'd0,32'd16,dut.CMD_END});
        expect_fault(9,dut.DEFAULT_CLEAR);

        // Malformed command lengths must beat END and unknown-op handling.
        for (int n = 0; n <= 33; n++)
            if (n != 16 && n != 32) bad_header(dut.CMD_END,n);
        bad_header(dut.CMD_CLEAR_COLOR,32'h0080_0010);
        bad_header(dut.CMD_FENCE,32'h0080_0020);
        bad_header(32'hdead_beef,32'h8000_0010);
        bad_header(dut.CMD_END,32'hffff_ffff);
        bad_header(dut.CMD_END,32,0,16);
        bad_header(dut.CMD_END,16,2);
        bad_header(dut.CMD_FENCE,32,2);
        start_buffer(32);
        reply(16,{64'd0,32'd16,32'hdead_beef});
        expect_fault(4,dut.DEFAULT_CLEAR);
        start_buffer(48);
        reply(16,{64'd0,32'd32,32'hdead_beef});
        reply(32,128'd0);
        expect_fault(5,dut.DEFAULT_CLEAR);
        start_buffer(48);
        reply(16,{64'd0,32'd32,dut.CMD_FENCE});
        reply(32,128'd0,2);
        expect_fault(5,dut.DEFAULT_CLEAR);
        $display("PASS command length at first AXI transfer: %0d buffers, %0d decisions",cases,decisions);
        $finish;
    end

    initial begin
        repeat (30000) @(posedge clk);
        $fatal(1,"command-length watchdog: cases=%0d state=%0d",cases,dut.render_state);
    end
endmodule
