`timescale 1ns / 1ps
// Real BAR registers, XPM CDC, sequencer and memory boundary. Reset generators
// and DDR are behavioral models; this does not validate the generated BD/IP.
module tb_mygpu_recovery_integration;
    reg control_clk = 0, gpu_clk = 0, tmu_clk = 0;
    always #2 control_clk = ~control_clk;
    always #1.25 gpu_clk = ~gpu_clk;
    always #1.041667 tmu_clk = ~tmu_clk;
    reg resetn = 0;
    wire isolate, reset_hold, drained, fault;
    reg [3:0] gpu_release = 0, tmu_release = 0;
    wire gpu_resetn = gpu_release[3], tmu_resetn = tmu_release[3];
    always @(posedge gpu_clk or negedge resetn or posedge reset_hold)
        if (!resetn || reset_hold) gpu_release <= 0;
        else gpu_release <= {gpu_release[2:0], 1'b1};
    always @(posedge tmu_clk or negedge resetn or posedge reset_hold)
        if (!resetn || reset_hold) tmu_release <= 0;
        else tmu_release <= {tmu_release[2:0], 1'b1};

    reg [31:0] awaddr = 0, wdata = 0, araddr = 0;
    reg [3:0] wstrb = 0;
    reg awvalid = 0, wvalid = 0, bready = 0, arvalid = 0, rready = 0;
    wire awready, wready, bvalid, arready, rvalid;
    wire [31:0] rdata;
    axi_lite_status_regs #(.RECOVERY_TIMEOUT_CYCLES(512)) regs (
        .s_axi_aclk(control_clk), .s_axi_aresetn(resetn),
        .status_ddr_clk(gpu_clk), .status_gpu_clk(gpu_clk),
        .status_tmu_clk(tmu_clk), .status_user_lnk_up(1'b1),
        .status_ddr_calib_done(1'b1), .status_xdma_aresetn(resetn),
        .status_gpu_clk_locked(1'b1), .status_gpu_resetn(gpu_resetn),
        .status_tmu_resetn(tmu_resetn), .status_ddr_ui_reset(1'b0),
        .status_xdma_axi(512'd0), .status_ddr_axi(512'd0),
        .recovery_drained(drained), .recovery_fault(fault),
        .recovery_isolate(isolate), .recovery_reset_hold(reset_hold),
        .s_axi_awaddr(awaddr), .s_axi_awprot(3'd0),
        .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb),
        .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arprot(3'd0),
        .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(),
        .s_axi_rvalid(rvalid), .s_axi_rready(rready)
    );

    reg gpu_awvalid = 0, gpu_wvalid = 0, gpu_wlast = 0;
    reg [7:0] gpu_awlen = 0;
    wire gpu_awready, gpu_wready, gpu_bvalid;
    wire ddr_awvalid, ddr_wvalid, ddr_wlast, ddr_bready;
    wire [7:0] ddr_awlen;
    wire [15:0] ddr_wstrb;
    reg ddr_bvalid = 0, allow_response = 1;
    reg pending_b = 0;
    integer beats_left = 0, writes = 0, padded = 0, responses = 0;
    integer assertions = 0;
    mygpu_axi_recovery_bridge bridge (
        .clk(gpu_clk), .resetn(resetn), .isolate(isolate),
        .drained(drained), .fault(fault),
        .s_axi_awid(4'd3), .s_axi_awaddr(64'h1000),
        .s_axi_awlen(gpu_awlen), .s_axi_awsize(3'd4),
        .s_axi_awburst(2'b01), .s_axi_awlock(1'b0),
        .s_axi_awcache(4'd0), .s_axi_awprot(3'd0), .s_axi_awqos(4'd0),
        .s_axi_awvalid(gpu_awvalid), .s_axi_awready(gpu_awready),
        .s_axi_wdata(128'h0123456789abcdef0123456789abcdef),
        .s_axi_wstrb(16'hffff), .s_axi_wlast(gpu_wlast),
        .s_axi_wvalid(gpu_wvalid), .s_axi_wready(gpu_wready),
        .s_axi_bid(), .s_axi_bresp(), .s_axi_bvalid(gpu_bvalid),
        .s_axi_bready(1'b1),
        .s_axi_arid(4'd0), .s_axi_araddr(64'd0), .s_axi_arlen(8'd0),
        .s_axi_arsize(3'd4), .s_axi_arburst(2'b01), .s_axi_arlock(1'b0),
        .s_axi_arcache(4'd0), .s_axi_arprot(3'd0), .s_axi_arqos(4'd0),
        .s_axi_arvalid(1'b0), .s_axi_arready(), .s_axi_rid(),
        .s_axi_rdata(), .s_axi_rresp(), .s_axi_rlast(), .s_axi_rvalid(),
        .s_axi_rready(1'b1),
        .m_axi_awid(), .m_axi_awaddr(), .m_axi_awlen(ddr_awlen),
        .m_axi_awsize(), .m_axi_awburst(), .m_axi_awlock(),
        .m_axi_awcache(), .m_axi_awprot(), .m_axi_awqos(),
        .m_axi_awvalid(ddr_awvalid), .m_axi_awready(1'b1),
        .m_axi_wdata(), .m_axi_wstrb(ddr_wstrb), .m_axi_wlast(ddr_wlast),
        .m_axi_wvalid(ddr_wvalid), .m_axi_wready(1'b1),
        .m_axi_bid(4'd3), .m_axi_bresp(2'd0),
        .m_axi_bvalid(ddr_bvalid), .m_axi_bready(ddr_bready),
        .m_axi_arid(), .m_axi_araddr(), .m_axi_arlen(), .m_axi_arsize(),
        .m_axi_arburst(), .m_axi_arlock(), .m_axi_arcache(),
        .m_axi_arprot(), .m_axi_arqos(), .m_axi_arvalid(),
        .m_axi_arready(1'b1), .m_axi_rid(4'd0), .m_axi_rdata(128'd0),
        .m_axi_rresp(2'd0), .m_axi_rlast(1'b0), .m_axi_rvalid(1'b0),
        .m_axi_rready()
    );

    task check;
        input condition;
        input [639:0] message;
        begin
            assertions = assertions + 1;
            if (condition !== 1'b1) begin
                $display("FAIL: %0s at %0t", message, $time);
                $fatal(1);
            end
        end
    endtask

    // One burst at a time suffices here; the boundary unit bench tests queues,
    // read interleaving and independent channel backpressure adversarially.
    always @(posedge gpu_clk) begin
        if (!resetn) begin
            ddr_bvalid <= 0;
            pending_b <= 0;
            beats_left <= 0;
        end else begin
            if (ddr_awvalid) begin
                check(beats_left == 0, "new AW after earlier W completion");
                beats_left <= ddr_awlen + 1;
            end
            if (ddr_wvalid) begin
                check(beats_left > 0, "DDR W has an accepted AW");
                check(ddr_wlast == (beats_left == 1), "DDR WLAST matches length");
                beats_left <= beats_left - 1;
                if (ddr_wstrb == 0) padded <= padded + 1;
                else writes <= writes + 1;
                if (ddr_wlast) pending_b <= 1;
            end
            if (pending_b && allow_response) begin
                ddr_bvalid <= 1;
                pending_b <= 0;
            end
            if (ddr_bvalid && ddr_bready) begin
                ddr_bvalid <= 0;
                responses <= responses + 1;
            end
            if (reset_hold) begin
                check(isolate && drained, "soft reset only after AXI drain");
                check(beats_left == 0 && !pending_b && !ddr_bvalid,
                      "DDR has no outstanding work during soft reset");
            end
            check(!fault, "no unexpected protocol fault");
        end
    end

    task bar_write;
        input [31:0] address, value;
        input [3:0] strobes;
        begin
            @(negedge control_clk); awaddr = address; awvalid = 1;
            @(posedge control_clk); while (!awready) @(posedge control_clk);
            @(negedge control_clk); awvalid = 0;
            repeat (3) @(negedge control_clk);
            wdata = value; wstrb = strobes; wvalid = 1;
            @(posedge control_clk); while (!wready) @(posedge control_clk);
            @(negedge control_clk); wvalid = 0; bready = 1;
            @(posedge control_clk); while (!bvalid) @(posedge control_clk);
            @(negedge control_clk); bready = 0;
        end
    endtask
    task bar_read;
        input [31:0] address;
        output [31:0] value;
        begin
            @(negedge control_clk); araddr = address; arvalid = 1;
            @(posedge control_clk); while (!arready) @(posedge control_clk);
            @(negedge control_clk); arvalid = 0;
            while (!rvalid) @(negedge control_clk);
            value = rdata;
            repeat (3) begin
                @(negedge control_clk);
                check(rvalid && rdata == value, "BAR read stable under backpressure");
            end
            rready = 1;
            @(negedge control_clk); rready = 0;
        end
    endtask
    task submit_partial;
        input [7:0] length;
        begin
            @(negedge gpu_clk); gpu_awlen = length; gpu_awvalid = 1;
            @(posedge gpu_clk); while (!gpu_awready) @(posedge gpu_clk);
            @(negedge gpu_clk); gpu_awvalid = 0;
            gpu_wlast = (length == 0); gpu_wvalid = 1;
            @(posedge gpu_clk); while (!gpu_wready) @(posedge gpu_clk);
            @(negedge gpu_clk); gpu_wvalid = 0;
        end
    endtask
    task wait_result;
        input expect_failure;
        reg [31:0] value;
        integer n;
        begin : poll
            for (n = 0; n < 180; n = n + 1) begin
                bar_read(32'ha8, value);
                if (!value[0] && (value[1] || value[2])) begin
                    check(value[2] == expect_failure, "recovery result");
                    if (!expect_failure) begin
                        check(value[1] && !value[4] && !value[3], "success released resets/isolation");
                        check(gpu_resetn && tmu_resetn && !isolate, "CDC release acknowledged");
                    end
                    disable poll;
                end
            end
            check(0, "BAR recovery poll timeout");
        end
    endtask
    reg [31:0] value;
    integer before_responses;
    initial begin
        repeat (12) @(negedge control_clk); resetn = 1;
        repeat (12) @(negedge control_clk);
        bar_read(32'h0, value); check(value == 32'h47504435, "legacy diagnostic magic");
        bar_read(32'ha0, value); check(value == 32'h47524331, "recovery capability magic");
        bar_write(32'h18, 32'h12345678, 4'hf);
        bar_write(32'ha4, 32'd1, 4'he); // low byte disabled, no request
        bar_read(32'ha8, value); check(value == 0, "request honors WSTRB");

        // Hung producer sent AWLEN=3 and only one data beat. Recovery completes
        // the burst without modifying its remaining bytes before resetting.
        submit_partial(3);
        repeat (6) @(negedge gpu_clk);
        bar_write(32'ha4, 1, 4'h1);
        wait_result(0);
        bar_read(32'hac, value); check(value == 1, "first generation");
        check(writes == 1 && padded == 3 && responses == 1, "partial write safely completed");
        bar_read(32'h18, value); check(value == 32'h12345678, "BAR remains alive across soft reset");

        // New producer after reset really reaches DDR and gets its response.
        before_responses = responses;
        submit_partial(0);
        repeat (16) @(negedge gpu_clk);
        check(responses == before_responses + 1 && writes == 2, "post-recovery transaction succeeds");
        bar_write(32'ha4, 1, 4'h1);
        wait_result(0);
        bar_read(32'hac, value); check(value == 2, "repeat recovery increments generation");

        // Nonresponsive DDR: never assert reset, never report success; even a
        // late response or repeated request cannot revive this terminal state.
        allow_response = 0;
        submit_partial(0);
        repeat (16) @(negedge gpu_clk);
        bar_write(32'ha4, 1, 4'h1);
        wait_result(1);
        bar_read(32'hb0, value); check(value == 1, "drain timeout reason");
        check(isolate && !reset_hold, "timeout isolates without unsafe reset");
        allow_response = 1;
        repeat (16) @(negedge gpu_clk);
        bar_write(32'ha4, 1, 4'h1);
        wait_result(1);
        bar_read(32'hac, value); check(value == 2, "failed recovery does not advance generation");
        check(!gpu_awready && !gpu_wready, "failed device rejects new traffic");
        $display("PASS: recovery integration BAR/CDC/drain/reset/resume (%0d checks)", assertions);
        $finish;
    end
    initial begin
        #100000;
        $fatal(1, "FAIL: recovery integration global timeout");
    end
endmodule
