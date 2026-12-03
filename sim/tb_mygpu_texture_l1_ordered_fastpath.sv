`timescale 1ns / 1ps

module tb_mygpu_texture_l1_ordered_fastpath;
    parameter integer REQUIRE_FAST_PATH = 0;
    localparam integer QUEUE_DEPTH = 2048;
    localparam [63:0] LINE_A = 64'h0000;
    localparam [63:0] LINE_B = 64'h0040;
    localparam [63:0] LINE_C = 64'h0080;
    localparam [63:0] LINE_D = 64'h00c0;
    localparam [63:0] LINE_E = 64'h0100;

    reg clk = 1'b0;
    always #5 clk = !clk;
    reg resetn = 1'b0;
    reg flush = 1'b0;
    wire ready;
    reg lookup_valid = 1'b0;
    reg [63:0] lookup_addr = 64'd0;
    reg [1:0] lookup_token = 2'd0;
    wire lookup_rsp_valid;
    wire lookup_rsp_hit;
    wire [127:0] lookup_rsp_data;
    wire [127:0] lookup_decode_data;
    wire [1:0] lookup_rsp_token;
    wire [63:0] lookup_rsp_line_addr;
    wire [1:0] lookup_rsp_set;
    wire [57:0] lookup_rsp_tag;
    wire [1:0] lookup_rsp_beat;
    wire [1:0] lookup_rsp_word;
    wire [1:0] lookup_rsp_byte;
    wire [1:0] lookup_rsp_way;
    wire [1:0] lookup_rsp_fill_way;
    reg reserve_valid = 1'b0;
    reg [1:0] reserve_set = 2'd0;
    reg [1:0] reserve_way = 2'd0;
    reg fill_write_valid = 1'b0;
    reg [1:0] fill_write_set = 2'd0;
    reg [1:0] fill_write_way = 2'd0;
    reg [1:0] fill_write_beat = 2'd0;
    reg [127:0] fill_write_data = 128'd0;
    reg fill_commit_valid = 1'b0;
    reg [1:0] fill_commit_set = 2'd0;
    reg [1:0] fill_commit_way = 2'd0;
    reg [57:0] fill_commit_tag = 58'd0;
    reg fill_abort_valid = 1'b0;
    reg [1:0] fill_abort_set = 2'd0;
    reg [1:0] fill_abort_way = 2'd0;

    mygpu_texture_l1_store #(
        .ADDR_WIDTH(64), .DATA_WIDTH(128), .SET_INDEX_WIDTH(2),
        .TOKEN_WIDTH(2)
    ) dut (
        .clk(clk), .resetn(resetn), .flush(flush), .ready(ready),
        .lookup_valid(lookup_valid), .lookup_addr(lookup_addr),
        .lookup_token(lookup_token), .lookup_rsp_valid(lookup_rsp_valid),
        .lookup_rsp_hit(lookup_rsp_hit), .lookup_rsp_data(lookup_rsp_data),
        .lookup_decode_data(lookup_decode_data),
        .lookup_rsp_token(lookup_rsp_token),
        .lookup_rsp_line_addr(lookup_rsp_line_addr),
        .lookup_rsp_set(lookup_rsp_set), .lookup_rsp_tag(lookup_rsp_tag),
        .lookup_rsp_beat(lookup_rsp_beat), .lookup_rsp_word(lookup_rsp_word),
        .lookup_rsp_byte(lookup_rsp_byte), .lookup_rsp_way(lookup_rsp_way),
        .lookup_rsp_fill_way(lookup_rsp_fill_way),
        .reserve_valid(reserve_valid), .reserve_set(reserve_set),
        .reserve_way(reserve_way), .fill_write_valid(fill_write_valid),
        .fill_write_set(fill_write_set), .fill_write_way(fill_write_way),
        .fill_write_beat(fill_write_beat), .fill_write_data(fill_write_data),
        .fill_commit_valid(fill_commit_valid),
        .fill_commit_set(fill_commit_set), .fill_commit_way(fill_commit_way),
        .fill_commit_tag(fill_commit_tag), .fill_abort_valid(fill_abort_valid),
        .fill_abort_set(fill_abort_set), .fill_abort_way(fill_abort_way)
    );

    function automatic [127:0] line_data(input [63:0] address);
        reg [31:0] signature;
        begin
            signature = 32'h1000_0000 + ({20'd0, address[15:4]} << 12);
            line_data = {signature + 32'd3, signature + 32'd2,
                         signature + 32'd1, signature};
        end
    endfunction

    reg expected_hit [0:QUEUE_DEPTH-1];
    reg [63:0] expected_address [0:QUEUE_DEPTH-1];
    reg [1:0] expected_token [0:QUEUE_DEPTH-1];
    integer expected_way [0:QUEUE_DEPTH-1];
    integer expected_fill_way [0:QUEUE_DEPTH-1];
    integer expected_age [0:QUEUE_DEPTH-1];
    integer accepted_cycle [0:QUEUE_DEPTH-1];
    integer write_index = 0;
    integer read_index = 0;
    integer cycle = 0;
    integer response_count = 0;
    integer canceled_count = 0;
    integer slow_latency_checks = 0;
    integer fast_latency_checks = 0;
    integer decode_checks = 0;
    integer cancellation_checks = 0;
    integer mutation_checks = 0;
    reg command_hit = 1'b0;
    integer command_way = -1;
    integer command_fill_way = -1;
    integer command_age = -1;
    reg previous_response_hit = 1'b0;
    reg [127:0] previous_response_data = 128'd0;

    // Requests and responses use an independent ordered queue. Timing checks
    // apply to controlled slow and eligible-fast cases, with a separate check
    // of the documented decode-data stage one clock after the raw response.
    always @(posedge clk) begin
        cycle = cycle + 1;
        if (!resetn || flush) begin
            canceled_count = canceled_count + write_index - read_index;
            read_index = write_index;
            previous_response_hit = 1'b0;
            #1;
            if (lookup_rsp_valid !== 1'b0)
                $fatal(1, "FAIL L1 response survived reset/flush");
        end else begin
            if (lookup_valid && ready) begin
                if (write_index == QUEUE_DEPTH)
                    $fatal(1, "FAIL L1 test queue exhausted");
                expected_hit[write_index] = command_hit;
                expected_address[write_index] = lookup_addr;
                expected_token[write_index] = lookup_token;
                expected_way[write_index] = command_way;
                expected_fill_way[write_index] = command_fill_way;
                expected_age[write_index] = command_age;
                accepted_cycle[write_index] = cycle;
                write_index = write_index + 1;
            end
            #1;
            if (previous_response_hit) begin
                if (lookup_decode_data !== previous_response_data)
                    $fatal(1, "FAIL L1 decode data lost response alignment");
                decode_checks = decode_checks + 1;
            end
            previous_response_hit = 1'b0;
            if (lookup_rsp_valid) begin
                if (read_index == write_index)
                    $fatal(1, "FAIL unexpected or duplicate L1 response");
                if (lookup_rsp_hit !== expected_hit[read_index] ||
                    lookup_rsp_token !== expected_token[read_index] ||
                    lookup_rsp_line_addr !==
                        {expected_address[read_index][63:4], 4'd0} ||
                    lookup_rsp_set !== expected_address[read_index][5:4] ||
                    lookup_rsp_tag !== expected_address[read_index][63:6] ||
                    lookup_rsp_beat !== 2'd0 ||
                    lookup_rsp_word !== expected_address[read_index][3:2] ||
                    lookup_rsp_byte !== expected_address[read_index][1:0])
                    $fatal(1, "FAIL L1 response order/identity index=%0d", read_index);
                if (expected_hit[read_index]) begin
                    if (lookup_rsp_data !== line_data(expected_address[read_index]) ||
                        lookup_rsp_way !== expected_way[read_index])
                        $fatal(1, "FAIL L1 data/resident way index=%0d", read_index);
                    previous_response_hit = 1'b1;
                    previous_response_data = lookup_rsp_data;
                end else if (expected_fill_way[read_index] >= 0 &&
                             lookup_rsp_fill_way !== expected_fill_way[read_index]) begin
                    $fatal(1, "FAIL L1 replacement/reservation way index=%0d", read_index);
                end
                if (expected_age[read_index] >= 0) begin
                    if (cycle - accepted_cycle[read_index] != expected_age[read_index])
                        $fatal(1, "FAIL L1 response age index=%0d got=%0d expected=%0d",
                               read_index, cycle - accepted_cycle[read_index],
                               expected_age[read_index]);
                    if (expected_age[read_index] == 0)
                        fast_latency_checks = fast_latency_checks + 1;
                    else
                        slow_latency_checks = slow_latency_checks + 1;
                end
                read_index = read_index + 1;
                response_count = response_count + 1;
            end
        end
    end

    task automatic drive_lookup_now(input [63:0] address, input integer token,
                                    input integer hit, input integer way,
                                    input integer age, input integer fill_way);
        begin
            lookup_valid = 1'b1;
            lookup_addr = address;
            lookup_token = token;
            command_hit = hit != 0;
            command_way = way;
            command_fill_way = fill_way;
            command_age = age;
        end
    endtask

    task automatic issue(input [63:0] address, input integer token,
                         input integer hit, input integer way,
                         input integer age, input integer fill_way);
        begin
            @(negedge clk);
            drive_lookup_now(address, token, hit, way, age, fill_way);
            @(posedge clk); #2;
            if (!ready) $fatal(1, "FAIL test lookup was not admitted");
        end
    endtask

    task automatic stop_lookups;
        begin
            @(negedge clk);
            lookup_valid = 1'b0;
            lookup_addr = ~lookup_addr;
            lookup_token = lookup_token + 2'd1;
        end
    endtask

    task automatic drain;
        integer guard;
        begin
            guard = 0;
            while (read_index != write_index && guard < 100) begin
                @(negedge clk);
                guard = guard + 1;
            end
            if (read_index != write_index)
                $fatal(1, "FAIL L1 response drain timed out");
            repeat (10) @(negedge clk);
        end
    endtask

    task automatic clear_mutations;
        begin
            reserve_valid = 1'b0;
            fill_write_valid = 1'b0;
            fill_commit_valid = 1'b0;
            fill_abort_valid = 1'b0;
        end
    endtask

    task automatic wait_ready;
        integer guard;
        begin
            guard = 0;
            while (!ready && guard < 40) begin
                @(negedge clk);
                guard = guard + 1;
            end
            if (!ready) $fatal(1, "FAIL L1 clear did not finish");
        end
    endtask

    task automatic fill_line(input [63:0] address, input [1:0] way);
        begin
            @(negedge clk);
            fill_write_valid = 1'b1;
            fill_write_set = address[5:4];
            fill_write_way = way;
            fill_write_data = line_data(address);
            @(negedge clk);
            fill_write_valid = 1'b0;
            fill_commit_valid = 1'b1;
            fill_commit_set = address[5:4];
            fill_commit_way = way;
            fill_commit_tag = address[63:6];
            @(negedge clk);
            fill_commit_valid = 1'b0;
            repeat (4) @(negedge clk);
        end
    endtask

    task automatic restore_lines;
        begin
            @(negedge clk);
            lookup_valid = 1'b0;
            clear_mutations();
            resetn = 1'b0;
            repeat (3) @(negedge clk);
            resetn = 1'b1;
            wait_ready();
            fill_line(LINE_A, 2'd0);
            fill_line(LINE_B, 2'd1);
            fill_line(LINE_C, 2'd2);
            fill_line(LINE_D, 2'd3);
        end
    endtask

    task automatic prime_a;
        begin
            issue(LINE_A, 0, 1, 0, -1, -1);
            stop_lookups();
            drain();
        end
    endtask

    task automatic noise_mutation(input integer kind);
        begin
            reserve_set = 2'd1;
            reserve_way = 2'd3;
            fill_write_set = 2'd1;
            fill_write_way = 2'd0;
            fill_write_data = line_data(64'h0010);
            fill_commit_set = 2'd1;
            fill_commit_way = 2'd0;
            fill_commit_tag = 58'd0;
            fill_abort_set = 2'd2;
            fill_abort_way = 2'd1;
            case (kind)
                0: reserve_valid = 1'b1;
                1: fill_write_valid = 1'b1;
                2: fill_commit_valid = 1'b1;
                3: fill_abort_valid = 1'b1;
            endcase
        end
    endtask

    task automatic check_mutation(input integer kind, input integer during_response);
        begin
            prime_a();
            if (during_response != 0) begin
                issue(LINE_A + 64'd11, kind, 1, 0,
                      REQUIRE_FAST_PATH != 0 ? 0 : 6, -1);
                @(negedge clk);
                lookup_valid = 1'b0;
                noise_mutation(kind);
            end else begin
                @(negedge clk);
                noise_mutation(kind);
                @(negedge clk);
                clear_mutations();
                drive_lookup_now(LINE_A + 64'd7, kind, 1, 0, -1, -1);
            end
            @(negedge clk);
            lookup_valid = 1'b0;
            clear_mutations();
            drain();
            mutation_checks = mutation_checks + 1;
        end
    endtask

    task automatic cancel_lookup(input integer use_reset, input integer offset,
                                 input integer fast);
        begin
            restore_lines();
            if (fast != 0) prime_a();
            @(negedge clk);
            drive_lookup_now(fast != 0 ? LINE_A : LINE_B, offset, 1,
                             fast != 0 ? 0 : 1, -1, -1);
            repeat (offset) @(negedge clk);
            if (use_reset != 0) resetn = 1'b0;
            else flush = 1'b1;
            @(negedge clk);
            lookup_valid = 1'b0;
            repeat (3) @(negedge clk);
            resetn = 1'b1;
            flush = 1'b0;
            wait_ready();
            repeat (10) @(negedge clk);
            issue(LINE_A, offset, 0, -1, 6, 0);
            stop_lookups();
            drain();
            cancellation_checks = cancellation_checks + 1;
        end
    endtask

    initial begin
        restore_lines();

        // The ordinary path retains exactly seven accepting-to-response edges.
        // Short gaps leave older requests in flight throughout this stream.
        for (integer index = 0; index < 128; index = index + 1) begin
            issue((index / 3 % 4) * 64'h40 + (index % 16), index, 1,
                  index / 3 % 4, 6, -1);
            if (index % 13 == 4) begin
                stop_lookups();
                @(negedge clk);
            end
        end
        stop_lookups();
        drain();

        prime_a();
        for (integer index = 0; index < 32; index = index + 1)
            issue(LINE_A + (index % 16), index, 1, 0,
                  REQUIRE_FAST_PATH != 0 ? 0 : 6, -1);
        stop_lookups();
        drain();

        // A cached B hit takes the ordinary route. Younger A queries must
        // remain ordered behind it even though A is initially the last line.
        prime_a();
        issue(LINE_B, 1, 1, 1, 6, -1);
        for (integer index = 0; index < 8; index = index + 1)
            issue(LINE_A + index, index, 1, 0, 6, -1);
        stop_lookups();
        drain();

        prime_a();
        issue(LINE_A + 64'd15, 3, 1, 0,
              REQUIRE_FAST_PATH != 0 ? 0 : 6, -1);
        issue(LINE_B, 2, 1, 1, 6, -1);
        issue(LINE_A, 1, 1, 0, 6, -1);
        stop_lookups();
        drain();

        // B's response schedules a delayed last-line update. A lookup on the
        // following empty-path edge must retain A's data and metadata.
        prime_a();
        issue(LINE_B, 2, 1, 1, 6, -1);
        stop_lookups();
        while (read_index != write_index) @(negedge clk);
        @(negedge clk);
        drive_lookup_now(LINE_A + 64'd5, 1, 1, 0, -1, -1);
        @(negedge clk);
        lookup_valid = 1'b0;
        drain();

        for (integer kind = 0; kind < 4; kind = kind + 1) begin
            check_mutation(kind, 0);
            check_mutation(kind, 1);
        end

        // A consumed hit updates the replacement pointer. The miss must
        // select the next way, and reserving/filling it must evict B.
        prime_a();
        issue(LINE_E, 0, 0, -1, 6, 1);
        stop_lookups();
        drain();
        @(negedge clk);
        reserve_valid = 1'b1;
        reserve_set = 2'd0;
        reserve_way = 2'd1;
        @(negedge clk);
        reserve_valid = 1'b0;
        fill_line(LINE_E, 2'd1);
        issue(LINE_E + 64'd9, 2, 1, 1, 6, -1);
        stop_lookups();
        drain();
        issue(LINE_B, 3, 0, -1, 6, 2);
        stop_lookups();
        drain();

        for (integer mode = 0; mode < 2; mode = mode + 1) begin
            for (integer offset = 0; offset < 8; offset = offset + 1)
                cancel_lookup(mode, offset, 0);
            for (integer offset = 0; offset < 2; offset = offset + 1)
                cancel_lookup(mode, offset, 1);
        end

        if (read_index != write_index || decode_checks == 0 ||
            slow_latency_checks < 128 || mutation_checks != 8 ||
            cancellation_checks != 20 ||
            (REQUIRE_FAST_PATH != 0 && fast_latency_checks < 32))
            $fatal(1, "FAIL incomplete ordered L1 regression coverage");
        $display("PASS ordered texture L1 fast path responses=%0d slow=%0d fast=%0d decode=%0d canceled=%0d mutations=%0d cancellation_cases=%0d require_fast=%0d",
                 response_count, slow_latency_checks, fast_latency_checks,
                 decode_checks, canceled_count, mutation_checks,
                 cancellation_checks, REQUIRE_FAST_PATH);
        $finish;
    end

    initial begin
        repeat (20000) @(posedge clk);
        $fatal(1, "FAIL ordered texture L1 regression timed out");
    end
endmodule
