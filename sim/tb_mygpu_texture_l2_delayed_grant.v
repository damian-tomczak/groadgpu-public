`timescale 1ns / 1ps

module tb_mygpu_texture_l2_delayed_grant;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg lane0_req = 1'b0;
    reg [63:0] lane0_addr = 64'h0000_0000_0000_1020;
    reg lane1_req = 1'b0;
    reg [63:0] lane1_addr = 64'h0000_0000_0000_2000;

    wire lane0_grant;
    wire lane1_grant;
    wire mem_read_req;
    wire [63:0] mem_read_addr;
    wire [2:0] mem_read_id;
    wire mem_read_rready;

    reg arvalid = 1'b0;
    reg arready = 1'b0;
    reg [2:0] captured_id = 3'd0;
    reg [63:0] captured_addr = 64'd0;
    reg [2:0] stalled_id = 3'd0;
    reg [63:0] stalled_addr = 64'd0;
    wire ar_hs = arvalid && arready;
    wire mem_read_grant = ar_hs;

    always #4 clk = ~clk;

    always @(posedge clk) begin
        if (!resetn) begin
            arvalid <= 1'b0;
            captured_id <= 3'd0;
            captured_addr <= 64'd0;
        end else if (ar_hs) begin
            arvalid <= 1'b0;
        end else if (!arvalid && mem_read_req) begin
            arvalid <= 1'b1;
            captured_id <= mem_read_id;
            captured_addr <= mem_read_addr;
        end
    end

    mygpu_texture_l2_cache #(
        .BANK_INDEX_WIDTH(2)
    ) dut (
        .clk(clk), .resetn(resetn), .flush(1'b0),
        .lane0_req(lane0_req), .lane0_addr(lane0_addr),
        .lane0_grant(lane0_grant), .lane0_rdata(), .lane0_rresp(),
        .lane0_rvalid(), .lane0_rready(1'b1),
        .lane1_req(lane1_req), .lane1_addr(lane1_addr),
        .lane1_grant(lane1_grant), .lane1_rdata(), .lane1_rresp(),
        .lane1_rvalid(), .lane1_rready(1'b1),
        .lane2_req(1'b0), .lane2_addr(64'd0),
        .lane2_grant(), .lane2_rdata(), .lane2_rresp(),
        .lane2_rvalid(), .lane2_rready(1'b1),
        .lane3_req(1'b0), .lane3_addr(64'd0),
        .lane3_grant(), .lane3_rdata(), .lane3_rresp(),
        .lane3_rvalid(), .lane3_rready(1'b1),
        .mem_read_req(mem_read_req), .mem_read_addr(mem_read_addr),
        .mem_read_id(mem_read_id), .mem_read_grant(mem_read_grant),
        .mem_read_grant_id(captured_id),
        .mem_read_response_id(3'd4), .mem_read_rdata(128'd0),
        .mem_read_rresp(2'b00), .mem_read_rlast(1'b0),
        .mem_read_rvalid(1'b0), .mem_read_rready(mem_read_rready),
        .busy(), .debug_hits(), .debug_misses(), .debug_fills(),
        .debug_flushes(), .debug_mem_reads(), .debug_bank_stalls(),
        .debug_max_outstanding(), .debug_parallel_cycles()
    );

    initial begin
        repeat (4) @(posedge clk);
        resetn = 1'b1;

        @(negedge clk);
        lane0_req = 1'b1;
        while (!lane0_grant) @(posedge clk);
        @(negedge clk);
        lane0_req = 1'b0;

        while (!arvalid || captured_id != 3'd4) @(posedge clk);

        @(negedge clk);
        lane1_req = 1'b1;
        while (!lane1_grant) @(posedge clk);
        @(negedge clk);
        lane1_req = 1'b0;

        stalled_id = mem_read_id;
        stalled_addr = mem_read_addr;
        repeat (5) begin
            @(posedge clk);
            if (!mem_read_req || mem_read_id != stalled_id ||
                mem_read_addr != stalled_addr) begin
                $display("FAIL L2 request slot changed while grant stalled");
                $finish;
            end
        end
        if (captured_id != 3'd4 || captured_addr != 64'h1020) begin
            $display("FAIL captured AXI request changed while stalled");
            $finish;
        end

        @(negedge clk);
        arready = 1'b1;
        @(posedge clk);
        #1;
        if (!mem_read_rready) begin
            $display("FAIL delayed grant did not reach captured L2 bank");
            $finish;
        end

        $display("PASS delayed L2 grant follows captured AXI ID");
        $finish;
    end

    initial begin
        repeat (200) @(posedge clk);
        $display("FAIL delayed L2 grant test timed out");
        $finish;
    end
endmodule
