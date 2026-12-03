`timescale 1ns / 1ps

module tb_mygpu_texture_read_arbiter;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg flush = 1'b0;
    reg [3:0] lane_req = 4'b0000;
    wire [3:0] lane_grant;
    wire [3:0] lane_rvalid;
    wire [127:0] lane0_rdata;
    wire [127:0] lane1_rdata;
    wire [127:0] lane2_rdata;
    wire [127:0] lane3_rdata;
    wire [1:0] lane0_rresp;
    wire [1:0] lane1_rresp;
    wire [1:0] lane2_rresp;
    wire [1:0] lane3_rresp;
    wire mem_read_req;
    wire [63:0] mem_read_addr;
    wire [2:0] mem_read_id;
    wire mem_read_grant = mem_read_req;
    wire [2:0] mem_read_grant_id = mem_read_id;
    reg [2:0] mem_read_response_id = 3'd0;
    reg [127:0] mem_read_rdata = 128'd0;
    reg [1:0] mem_read_rresp = 2'b00;
    reg mem_read_rlast = 1'b0;
    reg mem_read_rvalid = 1'b0;
    wire mem_read_rready;
    wire busy;
    wire [31:0] debug_hits;
    wire [31:0] debug_misses;
    wire [31:0] debug_fills;
    wire [31:0] debug_flushes;
    wire [31:0] debug_mem_reads;
    wire [31:0] debug_bank_stalls;
    wire [31:0] debug_max_outstanding;
    wire [31:0] debug_parallel_cycles;
    integer grant_count = 0;
    integer response_count [0:3];
    integer monitor_lane;
    integer stimulus_index;

    always #5 clk = ~clk;

    mygpu_texture_read_arbiter dut (
        .clk(clk),
        .resetn(resetn),
        .flush(flush),
        .lane0_req(lane_req[0]),
        .lane0_addr(64'h1000),
        .lane0_grant(lane_grant[0]),
        .lane0_rdata(lane0_rdata),
        .lane0_rresp(lane0_rresp),
        .lane0_rvalid(lane_rvalid[0]),
        .lane0_rready(1'b1),
        .lane1_req(lane_req[1]),
        .lane1_addr(64'h2000),
        .lane1_grant(lane_grant[1]),
        .lane1_rdata(lane1_rdata),
        .lane1_rresp(lane1_rresp),
        .lane1_rvalid(lane_rvalid[1]),
        .lane1_rready(1'b1),
        .lane2_req(lane_req[2]),
        .lane2_addr(64'h3000),
        .lane2_grant(lane_grant[2]),
        .lane2_rdata(lane2_rdata),
        .lane2_rresp(lane2_rresp),
        .lane2_rvalid(lane_rvalid[2]),
        .lane2_rready(1'b1),
        .lane3_req(lane_req[3]),
        .lane3_addr(64'h4000),
        .lane3_grant(lane_grant[3]),
        .lane3_rdata(lane3_rdata),
        .lane3_rresp(lane3_rresp),
        .lane3_rvalid(lane_rvalid[3]),
        .lane3_rready(1'b1),
        .mem_read_req(mem_read_req),
        .mem_read_addr(mem_read_addr),
        .mem_read_id(mem_read_id),
        .mem_read_grant(mem_read_grant),
        .mem_read_grant_id(mem_read_grant_id),
        .mem_read_response_id(mem_read_response_id),
        .mem_read_rdata(mem_read_rdata),
        .mem_read_rresp(mem_read_rresp),
        .mem_read_rlast(mem_read_rlast),
        .mem_read_rvalid(mem_read_rvalid),
        .mem_read_rready(mem_read_rready),
        .busy(busy),
        .debug_hits(debug_hits),
        .debug_misses(debug_misses),
        .debug_fills(debug_fills),
        .debug_flushes(debug_flushes),
        .debug_mem_reads(debug_mem_reads),
        .debug_bank_stalls(debug_bank_stalls),
        .debug_max_outstanding(debug_max_outstanding),
        .debug_parallel_cycles(debug_parallel_cycles)
    );

    always @(posedge clk) begin
        if (|lane_grant) begin
            lane_req <= lane_req & ~lane_grant;
            grant_count <= grant_count + 1;
        end
        for (monitor_lane = 0; monitor_lane < 4; monitor_lane = monitor_lane + 1)
            if (lane_rvalid[monitor_lane])
                response_count[monitor_lane] <= response_count[monitor_lane] + 1;
    end

    task send_beat;
        input [1:0] lane;
        input last;
        input [7:0] sequence;
        begin
            @(negedge clk);
            mem_read_response_id = {1'b0, lane};
            mem_read_rdata = {112'd0, lane, 6'd0, sequence};
            mem_read_rlast = last;
            mem_read_rvalid = 1'b1;
            while (!mem_read_rready)
                @(negedge clk);
            @(negedge clk);
            mem_read_rvalid = 1'b0;
            mem_read_rlast = 1'b0;
        end
    endtask

    initial begin
        for (stimulus_index = 0; stimulus_index < 4; stimulus_index = stimulus_index + 1)
            response_count[stimulus_index] = 0;
        repeat (4) @(posedge clk);
        @(negedge clk);
        resetn = 1'b1;
        @(negedge clk);
        lane_req = 4'b1111;
        while (grant_count != 4)
            @(negedge clk);
        repeat (2) @(posedge clk);
        if (!busy || dut.outstanding != 4'b1111 ||
            debug_misses != 32'd4 || debug_mem_reads != 32'd4 ||
            debug_max_outstanding != 32'd4) begin
            $display("FAIL four outstanding requests outstanding=%b misses=%0d reads=%0d max=%0d",
                     dut.outstanding, debug_misses, debug_mem_reads,
                     debug_max_outstanding);
            $finish;
        end

        // send_beat advances clocks, so its loop index must be independent
        // of the response monitor running on every rising edge.
        for (stimulus_index = 0; stimulus_index < 3; stimulus_index = stimulus_index + 1) begin
            send_beat(2'd0, 1'b0, stimulus_index[7:0]);
            send_beat(2'd1, 1'b0, stimulus_index[7:0]);
            send_beat(2'd2, 1'b0, stimulus_index[7:0]);
            send_beat(2'd3, 1'b0, stimulus_index[7:0]);
        end
        if (dut.outstanding != 4'b1111 || debug_fills != 32'd0) begin
            $display("FAIL non-final beat retired a burst outstanding=%b fills=%0d",
                     dut.outstanding, debug_fills);
            $finish;
        end

        send_beat(2'd2, 1'b1, 8'd3);
        send_beat(2'd0, 1'b1, 8'd3);
        send_beat(2'd3, 1'b1, 8'd3);
        send_beat(2'd1, 1'b1, 8'd3);
        repeat (2) @(posedge clk);
        if (busy || dut.outstanding != 4'b0000 ||
            debug_fills != 32'd4 || debug_hits != 32'd0 ||
            response_count[0] != 4 || response_count[1] != 4 ||
            response_count[2] != 4 || response_count[3] != 4) begin
            $display("FAIL burst completion busy=%0d outstanding=%b fills=%0d responses=%0d/%0d/%0d/%0d",
                     busy, dut.outstanding, debug_fills,
                     response_count[0], response_count[1],
                     response_count[2], response_count[3]);
            $finish;
        end

        $display("PASS direct four-lane texture AXI arbiter preserves four-beat bursts");
        $finish;
    end
endmodule
