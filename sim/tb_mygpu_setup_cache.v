`timescale 1ns / 1ps

module tb_mygpu_setup_cache;
    localparam [63:0] SETUP_BASE = 64'h0000_0000_9100_0000;
    localparam integer SET_INDEX_WIDTH = 4;
    localparam integer SETS = 1 << SET_INDEX_WIDTH;
    localparam integer TAG_STRIDE = 4 * SETS;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg flush = 1'b0;
    reg [3:0] lane_req = 4'b0000;
    reg [127:0] lane_triangle = 128'd0;
    wire [3:0] lane_grant;
    wire [511:0] lane_rdata;
    wire [7:0] lane_rresp;
    wire [3:0] lane_rlast;
    wire [3:0] lane_rvalid;

    wire mem_read_req;
    wire [63:0] mem_read_addr;
    wire [1:0] mem_read_id;
    wire mem_read_grant;
    reg mem_grant_enable = 1'b1;
    reg [1:0] mem_read_grant_id = 2'd0;
    reg [1:0] mem_read_response_id = 2'd0;
    reg [127:0] mem_read_rdata = 128'd0;
    reg [1:0] mem_read_rresp = 2'b00;
    reg mem_read_rlast = 1'b0;
    reg mem_read_rvalid = 1'b0;
    reg mem_response_enable = 1'b1;
    reg continuous_beats = 1'b0;
    reg inject_read_error = 1'b0;
    wire mem_read_rready;
    wire busy;
    wire [31:0] debug_hits;
    wire [31:0] debug_misses;
    wire [31:0] debug_fills;
    wire [31:0] debug_coalesced;

    reg [3:0] memory_active = 4'b0000;
    reg [3:0] memory_beat [0:3];
    reg [63:0] memory_addr [0:3];
    reg [1:0] response_rr = 2'd0;
    integer burst_count = 0;
    integer active_count = 0;
    integer max_active = 0;
    integer memory_i;

    always #4 clk = ~clk;

    function [127:0] make_beat;
        input [63:0] byte_addr;
        input [3:0] beat;
        reg [31:0] word_addr;
        begin
            word_addr = byte_addr[31:2] + {26'd0, beat, 2'b00};
            make_beat = {
                word_addr + 32'd3,
                word_addr + 32'd2,
                word_addr + 32'd1,
                word_addr
            };
        end
    endfunction

    function [2:0] pick_response;
        input [3:0] active;
        input [1:0] start_id;
        integer offset;
        reg [1:0] candidate;
        reg found;
        begin
            pick_response = {1'b0, start_id};
            found = 1'b0;
            for (offset = 0; offset < 4; offset = offset + 1) begin
                candidate = start_id + offset;
                if (!found && active[candidate]) begin
                    pick_response = {1'b1, candidate};
                    found = 1'b1;
                end
            end
        end
    endfunction

    function integer count_active;
        input [3:0] active;
        begin
            count_active = active[0] + active[1] +
                active[2] + active[3];
        end
    endfunction

    wire [2:0] response_pick =
        pick_response(memory_active, response_rr);
    assign mem_read_grant =
        mem_grant_enable && mem_read_req &&
        !memory_active[mem_read_id];

    always @* begin
        mem_read_grant_id = mem_read_id;
    end

    always @(posedge clk) begin
        if (!resetn) begin
            memory_active <= 4'b0000;
            response_rr <= 2'd0;
            mem_read_response_id <= 2'd0;
            mem_read_rdata <= 128'd0;
            mem_read_rresp <= 2'b00;
            mem_read_rlast <= 1'b0;
            mem_read_rvalid <= 1'b0;
            burst_count <= 0;
            active_count <= 0;
            max_active <= 0;
            for (memory_i = 0; memory_i < 4;
                 memory_i = memory_i + 1) begin
                memory_beat[memory_i] <= 4'd0;
                memory_addr[memory_i] <= 64'd0;
            end
        end else begin
            if (mem_read_grant) begin
                memory_active[mem_read_id] <= 1'b1;
                memory_beat[mem_read_id] <= 4'd0;
                memory_addr[mem_read_id] <= mem_read_addr;
                burst_count <= burst_count + 1;
            end

            if (mem_read_rvalid) begin
                if (mem_read_rready) begin
                    if (mem_read_rlast) begin
                        memory_active[mem_read_response_id] <= 1'b0;
                    end else begin
                        memory_beat[mem_read_response_id] <=
                            memory_beat[mem_read_response_id] + 4'd1;
                    end
                    response_rr <= mem_read_response_id + 2'd1;
                    if (continuous_beats && !mem_read_rlast &&
                        mem_response_enable) begin
                        mem_read_rvalid <= 1'b1;
                        mem_read_rdata <= make_beat(memory_addr[mem_read_response_id],
                            memory_beat[mem_read_response_id] + 4'd1);
                        mem_read_rlast <= memory_beat[mem_read_response_id] == 4'd8;
                        mem_read_rresp <= inject_read_error &&
                            memory_beat[mem_read_response_id] == 4'd3 ? 2'b10 : 2'b00;
                    end else begin
                        mem_read_rvalid <= 1'b0;
                        mem_read_rlast <= 1'b0;
                    end
                end
            end else if (mem_response_enable && response_pick[2]) begin
                mem_read_response_id <= response_pick[1:0];
                mem_read_rdata <= make_beat(
                    memory_addr[response_pick[1:0]],
                    memory_beat[response_pick[1:0]]);
                mem_read_rresp <= inject_read_error &&
                    memory_beat[response_pick[1:0]] == 4'd4 ? 2'b10 : 2'b00;
                mem_read_rlast <=
                    memory_beat[response_pick[1:0]] == 4'd9;
                mem_read_rvalid <= 1'b1;
            end

            active_count = count_active(memory_active);
            if (active_count > max_active)
                max_active <= active_count;
        end
    end

    mygpu_setup_cache #(
        .SET_INDEX_WIDTH(SET_INDEX_WIDTH)
    ) dut (
        .clk(clk), .resetn(resetn), .flush(flush),
        .lane0_req(lane_req[0]),
        .lane0_triangle(lane_triangle[31:0]),
        .lane0_grant(lane_grant[0]),
        .lane0_rdata(lane_rdata[127:0]),
        .lane0_rresp(lane_rresp[1:0]),
        .lane0_rlast(lane_rlast[0]),
        .lane0_rvalid(lane_rvalid[0]),
        .lane1_req(lane_req[1]),
        .lane1_triangle(lane_triangle[63:32]),
        .lane1_grant(lane_grant[1]),
        .lane1_rdata(lane_rdata[255:128]),
        .lane1_rresp(lane_rresp[3:2]),
        .lane1_rlast(lane_rlast[1]),
        .lane1_rvalid(lane_rvalid[1]),
        .lane2_req(lane_req[2]),
        .lane2_triangle(lane_triangle[95:64]),
        .lane2_grant(lane_grant[2]),
        .lane2_rdata(lane_rdata[383:256]),
        .lane2_rresp(lane_rresp[5:4]),
        .lane2_rlast(lane_rlast[2]),
        .lane2_rvalid(lane_rvalid[2]),
        .lane3_req(lane_req[3]),
        .lane3_triangle(lane_triangle[127:96]),
        .lane3_grant(lane_grant[3]),
        .lane3_rdata(lane_rdata[511:384]),
        .lane3_rresp(lane_rresp[7:6]),
        .lane3_rlast(lane_rlast[3]),
        .lane3_rvalid(lane_rvalid[3]),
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
        .debug_coalesced(debug_coalesced)
    );

    task fail;
        input [255:0] message;
        begin
            $display("FAIL %0s", message);
            $finish;
        end
    endtask

    task automatic issue_request;
        input integer lane;
        input [31:0] triangle;
        integer timeout;
        begin
            lane_triangle[lane * 32 +: 32] = triangle;
            lane_req[lane] = 1'b1;
            #1;
            if (lane_grant[lane])
                fail("request grant bypassed register stage");
            timeout = 0;
            while (timeout < 200) begin
                @(posedge clk);
                timeout = timeout + 1;
                if (lane_grant[lane]) begin
                    #1 lane_req[lane] = 1'b0;
                    timeout = 200;
                end
            end
            if (lane_req[lane])
                fail("request grant timeout");
        end
    endtask

    task automatic check_response;
        input integer lane;
        input [31:0] triangle;
        integer beat;
        integer timeout;
        reg [127:0] expected;
        begin
            beat = 0;
            timeout = 0;
            while (beat < 10 && timeout < 2000) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (lane_rvalid[lane]) begin
                    if (lane_rresp[lane * 2 +: 2] != 2'b00)
                        fail("unexpected response error");
                    expected = make_beat(
                        SETUP_BASE + ({32'd0, triangle} << 8), beat[3:0]);
                    if (lane_rdata[lane * 128 +: 128] !== expected) begin
                        $display("lane=%0d triangle=%0d beat=%0d actual=%032x expected=%032x",
                                 lane, triangle, beat,
                                 lane_rdata[lane * 128 +: 128], expected);
                        fail("response data mismatch");
                    end
                    if (lane_rlast[lane] != (beat == 9))
                        fail("response last mismatch");
                    beat = beat + 1;
                end
            end
            if (beat != 10)
                fail("response timeout");
        end
    endtask

    task automatic request_and_check;
        input integer lane;
        input [31:0] triangle;
        begin
            issue_request(lane, triangle);
            check_response(lane, triangle);
        end
    endtask

    task automatic hold_request_then_grant;
        reg [63:0] held_addr;
        reg [1:0] held_id;
        integer hold_cycle;
        begin
            wait (mem_read_req);
            #1;
            held_addr = mem_read_addr;
            held_id = mem_read_id;
            for (hold_cycle = 0; hold_cycle < 5;
                 hold_cycle = hold_cycle + 1) begin
                @(negedge clk);
                if (!mem_read_req || mem_read_addr !== held_addr ||
                    mem_read_id !== held_id)
                    fail("registered memory request changed before grant");
            end
            mem_grant_enable = 1'b1;
        end
    endtask

    integer bursts_before;
    integer set_number;

    initial begin
        repeat (5) @(posedge clk);
        resetn = 1'b1;
        repeat (3) @(posedge clk);

        fork
            request_and_check(0, 32'd0);
            request_and_check(1, 32'd0);
        join
        if (burst_count != 1)
            fail("coalesced requests issued more than one burst");
        if (debug_coalesced != 1 || debug_misses != 2 ||
            debug_fills != 1)
            fail("coalesced request counters mismatch");

        fork
            request_and_check(0, 32'd4);
            request_and_check(1, 32'd5);
            request_and_check(2, 32'd2);
            request_and_check(3, 32'd3);
        join
        if (burst_count != 5)
            fail("independent banks did not issue four fills");
        if (max_active < 4)
            fail("four bank misses were not outstanding together");

        bursts_before = burst_count;
        request_and_check(0, 32'd0);
        if (burst_count != bursts_before || debug_hits == 0)
            fail("cache hit unexpectedly accessed memory");

        request_and_check(0, TAG_STRIDE);
        request_and_check(0, 32'd0);
        request_and_check(0, 2 * TAG_STRIDE);
        bursts_before = burst_count;
        request_and_check(0, 32'd0);
        if (burst_count != bursts_before)
            fail("two-way LRU evicted the recently used line");
        request_and_check(0, TAG_STRIDE);
        if (burst_count != bursts_before + 1)
            fail("two-way LRU did not evict the least-recently used line");

        @(negedge clk);
        flush = 1'b1;
        @(negedge clk);
        flush = 1'b0;
        bursts_before = burst_count;
        request_and_check(0, 32'd0);
        if (burst_count != bursts_before + 1)
            fail("flush did not invalidate setup cache");

        // Reproduce a waiter joining on the exact cycle that the completed
        // miss starts its response to the previous lane. The newly joined
        // waiter must keep the MSHR alive for a second response.
        @(negedge clk);
        flush = 1'b1;
        @(negedge clk);
        flush = 1'b0;
        mem_response_enable = 1'b1;
        fork
            begin
                issue_request(0, 32'd101);
                check_response(0, 32'd101);
            end
            begin
                while (!(memory_active[1] && memory_beat[1] == 4'd9 &&
                         !mem_read_rvalid))
                    @(negedge clk);
                mem_response_enable = 1'b0;
                issue_request(1, 32'd101);
                while (dut.bank1.lookup_state != 2'd1)
                    @(negedge clk);
                mem_response_enable = 1'b1;
                check_response(1, 32'd101);
            end
        join

        mem_grant_enable = 1'b0;
        fork
            request_and_check(2, 32'd66);
            hold_request_then_grant();
        join

        // One record in each way of all 16 production sets of bank 2.
        // Verify every beat after all fills: even matching read and write
        // addressing errors cannot mask an alias between two records.
        @(negedge clk); flush = 1'b1;
        @(negedge clk); flush = 1'b0;
        bursts_before = burst_count;
        for (set_number = 0; set_number < SETS; set_number = set_number + 1) begin
            continuous_beats = set_number[0];
            request_and_check(0, 4 * set_number + 2);
            continuous_beats = !set_number[0];
            request_and_check(1, TAG_STRIDE + 4 * set_number + 2);
        end
        if (burst_count != bursts_before + 2 * SETS)
            fail("production bank 2 fill count");
        bursts_before = burst_count;
        for (set_number = SETS - 1; set_number >= 0; set_number = set_number - 1) begin
            request_and_check(2, TAG_STRIDE + 4 * set_number + 2);
            request_and_check(3, 4 * set_number + 2);
        end
        if (burst_count != bursts_before)
            fail("bank 2 resident records missed");

        // A partially written replacement must remain a miss after SLVERR.
        continuous_beats = 1'b1;
        inject_read_error = 1'b1;
        issue_request(0, 2 * TAG_STRIDE + 2);
        while (!lane_rvalid[0]) @(negedge clk);
        if (lane_rresp[1:0] !== 2'b10 || lane_rlast[0] !== 1'b1)
            fail("expected one terminating SLVERR");
        @(negedge clk);
        inject_read_error = 1'b0;
        bursts_before = burst_count;
        request_and_check(0, 2 * TAG_STRIDE + 2);
        if (burst_count != bursts_before + 1)
            fail("error line was published");

        // Reset the requester and responder halfway through a full-rate
        // fill, then refill a different set and verify its resident copy.
        issue_request(0, 3 * TAG_STRIDE + 2);
        while (!(mem_read_rvalid && mem_read_response_id == 2 &&
                 memory_beat[2] == 4)) @(negedge clk);
        resetn = 1'b0;
        repeat (2) @(negedge clk);
        resetn = 1'b1;
        request_and_check(0, TAG_STRIDE - 2);
        request_and_check(1, TAG_STRIDE - 2);
        if (burst_count != 1)
            fail("bank 2 did not refill after reset");

        $display("PASS setup bank 2 16 sets x 2 ways x 10 beats, contiguous/bubbled fills, SLVERR retry and mid-fill reset");
        $display("PASS shared banked two-way setup cache with coalesced misses");
        $finish;
    end

    initial begin
        #500000;
        fail("global timeout");
    end
endmodule
