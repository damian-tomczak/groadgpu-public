`timescale 1ns / 1ps

module tb_mygpu_texture_l2_cache;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg flush = 1'b0;

    reg lane0_req = 1'b0;
    reg [63:0] lane0_addr = 64'd0;
    wire lane0_grant;
    wire [127:0] lane0_rdata;
    wire [1:0] lane0_rresp;
    wire lane0_rvalid;
    reg lane0_rready = 1'b1;
    reg lane1_req = 1'b0;
    reg [63:0] lane1_addr = 64'd0;
    wire lane1_grant;
    wire [127:0] lane1_rdata;
    wire [1:0] lane1_rresp;
    wire lane1_rvalid;
    reg lane1_rready = 1'b1;
    reg lane2_req = 1'b0;
    reg [63:0] lane2_addr = 64'd0;
    wire lane2_grant;
    wire [127:0] lane2_rdata;
    wire [1:0] lane2_rresp;
    wire lane2_rvalid;
    reg lane2_rready = 1'b1;
    reg lane3_req = 1'b0;
    reg [63:0] lane3_addr = 64'd0;
    wire lane3_grant;
    wire [127:0] lane3_rdata;
    wire [1:0] lane3_rresp;
    wire lane3_rvalid;
    reg lane3_rready = 1'b1;

    wire mem_read_req;
    wire [63:0] mem_read_addr;
    wire [2:0] mem_read_id;
    wire mem_read_grant;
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

    reg [7:0] memory_active = 8'b00000000;
    reg [63:0] memory_addr [0:7];
    reg [2:0] response_rr = 3'd0;
    reg hold_responses = 1'b1;
    reg first_response_seen = 1'b0;
    integer burst_count = 0;
    integer memory_i;

    always #4 clk = ~clk;

    function [127:0] make_beat;
        input [63:0] byte_addr;
        reg [31:0] word_addr;
        begin
            word_addr = byte_addr[33:2];
            make_beat = {
                word_addr + 32'd3,
                word_addr + 32'd2,
                word_addr + 32'd1,
                word_addr
            };
        end
    endfunction

    function [3:0] pick_response;
        input [7:0] active;
        input [2:0] start_id;
        integer offset;
        reg [2:0] candidate;
        reg found;
        begin
            pick_response = {1'b0, start_id};
            found = 1'b0;
            for (offset = 0; offset < 8; offset = offset + 1) begin
                candidate = start_id + offset;
                if (!found && active[candidate]) begin
                    pick_response = {1'b1, candidate};
                    found = 1'b1;
                end
            end
        end
    endfunction

    wire [3:0] response_pick = pick_response(memory_active, response_rr);
    assign mem_read_grant = mem_read_req && !memory_active[mem_read_id];

    always @(posedge clk) begin
        if (!resetn) begin
            memory_active <= 8'b00000000;
            response_rr <= 3'd0;
            mem_read_response_id <= 3'd0;
            mem_read_rdata <= 128'd0;
            mem_read_rresp <= 2'b00;
            mem_read_rlast <= 1'b0;
            mem_read_rvalid <= 1'b0;
            first_response_seen <= 1'b0;
            burst_count <= 0;
            for (memory_i = 0; memory_i < 8; memory_i = memory_i + 1) begin
                memory_addr[memory_i] <= 64'd0;
            end
        end else begin
            if (mem_read_req && mem_read_grant) begin
                memory_active[mem_read_id] <= 1'b1;
                memory_addr[mem_read_id] <= mem_read_addr;
                burst_count <= burst_count + 1;
            end

            if (mem_read_rvalid) begin
                if (mem_read_rready) begin
                    first_response_seen <= 1'b1;
                    memory_active[mem_read_response_id] <= 1'b0;
                    response_rr <= mem_read_response_id + 3'd1;
                    mem_read_rvalid <= 1'b0;
                    mem_read_rlast <= 1'b0;
                end
            end else if (!hold_responses && response_pick[3]) begin
                mem_read_response_id <= response_pick[2:0];
                mem_read_rdata <= make_beat(
                    memory_addr[response_pick[2:0]]);
                mem_read_rresp <= 2'b00;
                mem_read_rlast <= 1'b1;
                mem_read_rvalid <= 1'b1;
            end
        end
    end

    mygpu_texture_l2_cache #(
        .BANK_INDEX_WIDTH(2)
    ) dut (
        .clk(clk), .resetn(resetn), .flush(flush),
        .lane0_req(lane0_req), .lane0_addr(lane0_addr),
        .lane0_grant(lane0_grant), .lane0_rdata(lane0_rdata),
        .lane0_rresp(lane0_rresp), .lane0_rvalid(lane0_rvalid),
        .lane0_rready(lane0_rready),
        .lane1_req(lane1_req), .lane1_addr(lane1_addr),
        .lane1_grant(lane1_grant), .lane1_rdata(lane1_rdata),
        .lane1_rresp(lane1_rresp), .lane1_rvalid(lane1_rvalid),
        .lane1_rready(lane1_rready),
        .lane2_req(lane2_req), .lane2_addr(lane2_addr),
        .lane2_grant(lane2_grant), .lane2_rdata(lane2_rdata),
        .lane2_rresp(lane2_rresp), .lane2_rvalid(lane2_rvalid),
        .lane2_rready(lane2_rready),
        .lane3_req(lane3_req), .lane3_addr(lane3_addr),
        .lane3_grant(lane3_grant), .lane3_rdata(lane3_rdata),
        .lane3_rresp(lane3_rresp), .lane3_rvalid(lane3_rvalid),
        .lane3_rready(lane3_rready),
        .mem_read_req(mem_read_req), .mem_read_addr(mem_read_addr),
        .mem_read_id(mem_read_id), .mem_read_grant(mem_read_grant),
        .mem_read_grant_id(mem_read_id),
        .mem_read_response_id(mem_read_response_id),
        .mem_read_rdata(mem_read_rdata), .mem_read_rresp(mem_read_rresp),
        .mem_read_rlast(mem_read_rlast),
        .mem_read_rvalid(mem_read_rvalid),
        .mem_read_rready(mem_read_rready), .busy(busy),
        .debug_hits(debug_hits), .debug_misses(debug_misses),
        .debug_fills(debug_fills), .debug_flushes(debug_flushes),
        .debug_mem_reads(debug_mem_reads),
        .debug_bank_stalls(debug_bank_stalls),
        .debug_max_outstanding(debug_max_outstanding),
        .debug_parallel_cycles(debug_parallel_cycles)
    );

    task check_lane_beat;
        input [1:0] lane;
        input [63:0] addr;
        input integer beat;
        begin
            case (lane)
                2'd0: if (lane0_rresp != 2'b00 ||
                    lane0_rdata != make_beat(addr + beat * 16)) begin
                    $display("FAIL lane0 beat=%0d got=%032h expected=%032h",
                             beat, lane0_rdata,
                             make_beat(addr + beat * 16));
                    $finish;
                end
                2'd1: if (lane1_rresp != 2'b00 ||
                    lane1_rdata != make_beat(addr + beat * 16)) begin
                    $display("FAIL lane1 beat=%0d", beat);
                    $finish;
                end
                2'd2: if (lane2_rresp != 2'b00 ||
                    lane2_rdata != make_beat(addr + beat * 16)) begin
                    $display("FAIL lane2 beat=%0d", beat);
                    $finish;
                end
                default: if (lane3_rresp != 2'b00 ||
                    lane3_rdata != make_beat(addr + beat * 16)) begin
                    $display("FAIL lane3 beat=%0d", beat);
                    $finish;
                end
            endcase
        end
    endtask

    task request_line;
        input [1:0] lane;
        input [63:0] addr;
        integer beat;
        begin
            @(negedge clk);
            case (lane)
                2'd0: begin lane0_addr = addr; lane0_req = 1'b1; end
                2'd1: begin lane1_addr = addr; lane1_req = 1'b1; end
                2'd2: begin lane2_addr = addr; lane2_req = 1'b1; end
                default: begin lane3_addr = addr; lane3_req = 1'b1; end
            endcase
            case (lane)
                2'd0: while (!lane0_grant) @(posedge clk);
                2'd1: while (!lane1_grant) @(posedge clk);
                2'd2: while (!lane2_grant) @(posedge clk);
                default: while (!lane3_grant) @(posedge clk);
            endcase
            @(negedge clk);
            case (lane)
                2'd0: lane0_req = 1'b0;
                2'd1: lane1_req = 1'b0;
                2'd2: lane2_req = 1'b0;
                default: lane3_req = 1'b0;
            endcase

            beat = 0;
            while (beat < 1) begin
                @(posedge clk);
                case (lane)
                    2'd0: if (lane0_rvalid) begin
                        check_lane_beat(lane, addr, beat);
                        beat = beat + 1;
                    end
                    2'd1: if (lane1_rvalid) begin
                        check_lane_beat(lane, addr, beat);
                        beat = beat + 1;
                    end
                    2'd2: if (lane2_rvalid) begin
                        check_lane_beat(lane, addr, beat);
                        beat = beat + 1;
                    end
                    default: if (lane3_rvalid) begin
                        check_lane_beat(lane, addr, beat);
                        beat = beat + 1;
                    end
                endcase
            end
        end
    endtask

    task request_four_banks;
        integer beat0;
        integer beat1;
        integer beat2;
        integer beat3;
        integer start_bursts;
        begin
            @(negedge clk);
            hold_responses = 1'b1;
            first_response_seen = 1'b0;
            start_bursts = burst_count;
            lane0_addr = 64'h1000;
            lane1_addr = 64'h1010;
            lane2_addr = 64'h1020;
            lane3_addr = 64'h1030;
            lane0_req = 1'b1;
            lane1_req = 1'b1;
            lane2_req = 1'b1;
            lane3_req = 1'b1;
            @(posedge clk);
            if (!lane0_grant || !lane1_grant ||
                !lane2_grant || !lane3_grant) begin
                $display("FAIL four-bank requests were not accepted together");
                $finish;
            end
            @(negedge clk);
            lane0_req = 1'b0;
            lane1_req = 1'b0;
            lane2_req = 1'b0;
            lane3_req = 1'b0;

            while (burst_count < start_bursts + 4) @(posedge clk);
            if (first_response_seen) begin
                $display("FAIL response arrived before four misses issued");
                $finish;
            end
            @(negedge clk);
            hold_responses = 1'b0;

            beat0 = 0;
            beat1 = 0;
            beat2 = 0;
            beat3 = 0;
            while (beat0 < 1 || beat1 < 1 || beat2 < 1 || beat3 < 1) begin
                @(posedge clk);
                if (lane0_rvalid) begin
                    check_lane_beat(2'd0, 64'h1000, beat0);
                    beat0 = beat0 + 1;
                end
                if (lane1_rvalid) begin
                    check_lane_beat(2'd1, 64'h1010, beat1);
                    beat1 = beat1 + 1;
                end
                if (lane2_rvalid) begin
                    check_lane_beat(2'd2, 64'h1020, beat2);
                    beat2 = beat2 + 1;
                end
                if (lane3_rvalid) begin
                    check_lane_beat(2'd3, 64'h1030, beat3);
                    beat3 = beat3 + 1;
                end
            end
        end
    endtask

    task request_same_bank_pair;
        integer lane0_accepted;
        integer lane1_accepted;
        integer beat0;
        integer beat1;
        integer start_bursts;
        begin
            @(negedge clk);
            hold_responses = 1'b1;
            first_response_seen = 1'b0;
            start_bursts = burst_count;
            lane0_addr = 64'h2000;
            lane1_addr = 64'h2100;
            lane0_req = 1'b1;
            lane1_req = 1'b1;
            lane0_accepted = 0;
            lane1_accepted = 0;

            while (!lane0_accepted || !lane1_accepted) begin
                @(posedge clk);
                if (lane0_grant)
                    lane0_accepted = 1;
                if (lane1_grant)
                    lane1_accepted = 1;
                @(negedge clk);
                if (lane0_accepted)
                    lane0_req = 1'b0;
                if (lane1_accepted)
                    lane1_req = 1'b0;
            end

            while (burst_count < start_bursts + 2) @(posedge clk);
            if (first_response_seen || memory_active[1:0] != 2'b11) begin
                $display("FAIL same-bank MSHRs were not issued before data");
                $finish;
            end
            @(negedge clk);
            hold_responses = 1'b0;

            beat0 = 0;
            beat1 = 0;
            while (beat0 < 1 || beat1 < 1) begin
                @(posedge clk);
                if (lane0_rvalid) begin
                    check_lane_beat(2'd0, 64'h2000, beat0);
                    beat0 = beat0 + 1;
                end
                if (lane1_rvalid) begin
                    check_lane_beat(2'd1, 64'h2100, beat1);
                    beat1 = beat1 + 1;
                end
            end
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        resetn = 1'b1;

        request_same_bank_pair();
        if (burst_count != 2 || debug_misses != 2 || debug_fills != 2 ||
            debug_mem_reads != 2 || debug_max_outstanding < 2) begin
            $display("FAIL same-bank bursts=%0d miss=%0d fill=%0d reads=%0d max=%0d",
                     burst_count, debug_misses, debug_fills,
                     debug_mem_reads, debug_max_outstanding);
            $finish;
        end

        request_four_banks();
        if (burst_count != 6 || debug_misses != 6 || debug_fills != 6 ||
            debug_mem_reads != 6 || debug_max_outstanding < 4 ||
            debug_parallel_cycles == 0) begin
            $display("FAIL parallel bursts=%0d miss=%0d fill=%0d reads=%0d max=%0d parallel=%0d",
                     burst_count, debug_misses, debug_fills,
                     debug_mem_reads, debug_max_outstanding,
                     debug_parallel_cycles);
            $finish;
        end

        request_line(2'd0, 64'h1000);
        request_line(2'd1, 64'h1010);
        request_line(2'd2, 64'h1020);
        request_line(2'd3, 64'h1030);
        @(negedge clk);
        if (burst_count != 6 || debug_hits != 4 || debug_misses != 6 ||
            debug_fills != 6 || debug_flushes != 0) begin
            $display("FAIL cache hits bursts=%0d h=%0d m=%0d f=%0d flush=%0d",
                     burst_count, debug_hits, debug_misses,
                     debug_fills, debug_flushes);
            $finish;
        end

        @(negedge clk);
        flush = 1'b1;
        @(negedge clk);
        flush = 1'b0;
        request_line(2'd3, 64'h1000);
        @(negedge clk);
        if (burst_count != 7 || debug_hits != 4 || debug_misses != 7 ||
            debug_fills != 7 || debug_flushes != 1 ||
            debug_mem_reads != 7) begin
            $display("FAIL flush bursts=%0d h=%0d m=%0d f=%0d flush=%0d reads=%0d",
                     burst_count, debug_hits, debug_misses,
                     debug_fills, debug_flushes, debug_mem_reads);
            $finish;
        end

        $display("PASS nonblocking four-bank texture L2 max=%0d parallel=%0d stalls=%0d",
                 debug_max_outstanding, debug_parallel_cycles,
                 debug_bank_stalls);
        $finish;
    end
endmodule
