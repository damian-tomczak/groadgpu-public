`timescale 1ns / 1ps

module tb_mygpu_texture_l1_store #(
    parameter integer FAST_LAST_LINE = 1
);
    localparam integer ADDR_WIDTH = 64;
    localparam integer DATA_WIDTH = 128;
    localparam integer SET_INDEX_WIDTH = 10;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg flush = 1'b0;
    wire ready;
    reg lookup_valid = 1'b0;
    reg [ADDR_WIDTH-1:0] lookup_addr = 64'd0;
    reg [1:0] lookup_token = 2'd0;
    wire lookup_rsp_valid;
    wire lookup_rsp_hit;
    wire [DATA_WIDTH-1:0] lookup_rsp_data;
    wire [DATA_WIDTH-1:0] lookup_decode_data;
    wire [31:0] lookup_decode_word;
    wire [1:0] lookup_rsp_token;
    wire [ADDR_WIDTH-1:0] lookup_rsp_line_addr;
    wire [SET_INDEX_WIDTH-1:0] lookup_rsp_set;
    wire [ADDR_WIDTH-SET_INDEX_WIDTH-5:0] lookup_rsp_tag;
    wire [1:0] lookup_rsp_beat;
    wire [1:0] lookup_rsp_word;
    wire [1:0] lookup_rsp_byte;
    wire [1:0] lookup_rsp_way;
    wire [1:0] lookup_rsp_fill_way;
    reg reserve_valid = 1'b0;
    reg [SET_INDEX_WIDTH-1:0] reserve_set = 0;
    reg [1:0] reserve_way = 0;
    reg fill_write_valid = 1'b0;
    reg [SET_INDEX_WIDTH-1:0] fill_write_set = 0;
    reg [1:0] fill_write_way = 0;
    reg [1:0] fill_write_beat = 0;
    reg [DATA_WIDTH-1:0] fill_write_data = 0;
    reg fill_commit_valid = 1'b0;
    reg [SET_INDEX_WIDTH-1:0] fill_commit_set = 0;
    reg [1:0] fill_commit_way = 0;
    reg [ADDR_WIDTH-SET_INDEX_WIDTH-5:0] fill_commit_tag = 0;
    reg fill_abort_valid = 1'b0;
    reg [SET_INDEX_WIDTH-1:0] fill_abort_set = 0;
    reg [1:0] fill_abort_way = 0;

    integer line_index;
    integer beat_index;
    integer replay_response_count = 0;
    integer replay_count_before;
    reg [1:0] selected_way [0:3];
    reg [63:0] line_addr;
    integer idle_cycle;
    integer cancel_kind, cancel_phase;
    integer burst_checks = 0, decode_checks = 0, cancellation_checks = 0;
    integer serial_slow_checks = 0, serial_fast_checks = 0;
    integer response_decode_checks = 0;
    reg [127:0] expected_response_decode;
    reg [31:0] expected_response_word;
    reg expected_valid [0:135];
    reg [63:0] expected_addr [0:135];
    reg [1:0] expected_token [0:135];
    reg [127:0] expected_data [0:135];

    always #5 clk = ~clk;

    always @(posedge clk) begin
        if (resetn && dut.response_valid && dut.response_replay)
            replay_response_count <= replay_response_count + 1;
    end

    // Check the decode boundary for ordinary and one-edge responses alike.
    // Sample response data before the edge and compare its registered local
    // decode value afterwards, independently of the internal response path.
    always @(posedge clk) begin
        if (resetn && !flush && lookup_rsp_valid) begin
            expected_response_decode = lookup_rsp_data;
            expected_response_word = lookup_rsp_data[32*lookup_rsp_word +: 32];
            #1;
            if (lookup_decode_data !== expected_response_decode)
                $fatal(1, "FAIL L1 response/decode one-edge alignment");
            if (lookup_decode_word !== expected_response_word)
                $fatal(1, "FAIL L1 decoded word expected=%h actual=%h",
                       expected_response_word, lookup_decode_word);
            response_decode_checks = response_decode_checks + 1;
        end
    end

    mygpu_texture_l1_store #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .SET_INDEX_WIDTH(SET_INDEX_WIDTH),
        .TOKEN_WIDTH(2)
    ) dut (
        .clk(clk),
        .resetn(resetn),
        .flush(flush),
        .ready(ready),
        .lookup_valid(lookup_valid),
        .lookup_addr(lookup_addr),
        .lookup_token(lookup_token),
        .lookup_rsp_valid(lookup_rsp_valid),
        .lookup_rsp_hit(lookup_rsp_hit),
        .lookup_rsp_data(lookup_rsp_data),
        .lookup_decode_data(lookup_decode_data),
        .lookup_decode_word(lookup_decode_word),
        .lookup_rsp_token(lookup_rsp_token),
        .lookup_rsp_line_addr(lookup_rsp_line_addr),
        .lookup_rsp_set(lookup_rsp_set),
        .lookup_rsp_tag(lookup_rsp_tag),
        .lookup_rsp_beat(lookup_rsp_beat),
        .lookup_rsp_word(lookup_rsp_word),
        .lookup_rsp_byte(lookup_rsp_byte),
        .lookup_rsp_way(lookup_rsp_way),
        .lookup_rsp_fill_way(lookup_rsp_fill_way),
        .reserve_valid(reserve_valid),
        .reserve_set(reserve_set),
        .reserve_way(reserve_way),
        .fill_write_valid(fill_write_valid),
        .fill_write_set(fill_write_set),
        .fill_write_way(fill_write_way),
        .fill_write_beat(fill_write_beat),
        .fill_write_data(fill_write_data),
        .fill_commit_valid(fill_commit_valid),
        .fill_commit_set(fill_commit_set),
        .fill_commit_way(fill_commit_way),
        .fill_commit_tag(fill_commit_tag),
        .fill_abort_valid(fill_abort_valid),
        .fill_abort_set(fill_abort_set),
        .fill_abort_way(fill_abort_way)
    );

    // Unaccepted payload may change every clock. A valid lookup must retain
    // its own address/token through all cache stages despite these idle inputs.
    task change_idle_lookup_payload;
        begin
            lookup_addr = {lookup_addr[30:0], lookup_addr[63:31]} ^
                64'hd317_6a8c_5942_e0bf;
            lookup_token = lookup_token + 2'd1;
        end
    endtask

    // Independent cycle/data oracle: seven accepting-to-response edges and
    // one further edge to the local decode output. Interleaved bubbles alter
    // payload only; unrelated fills exercise both URAM ports concurrently.
    task check_burst;
        integer cycle_index, way_index, expected_index;
        reg [31:0] signature;
        begin
            for (cycle_index=0; cycle_index<136; cycle_index=cycle_index+1) begin
                @(negedge clk);
                expected_valid[cycle_index] = cycle_index < 128 &&
                    cycle_index % 13 != 4 && cycle_index % 13 != 5;
                way_index = (cycle_index / 3) % 4;
                expected_addr[cycle_index] = way_index * 64'h4000 + (cycle_index % 16);
                expected_token[cycle_index] = cycle_index % 4;
                signature = 32'h10000000 + way_index * 32'h1000;
                expected_data[cycle_index] = {signature+32'd3, signature+32'd2,
                                              signature+32'd1, signature};
                lookup_valid = expected_valid[cycle_index];
                lookup_addr = expected_addr[cycle_index];
                lookup_token = expected_token[cycle_index];
                if (!lookup_valid) change_idle_lookup_payload;
                fill_write_valid = cycle_index < 120 && cycle_index % 17 == 3;
                fill_write_set = 10'h321; fill_write_way = 2'd1;
                fill_write_data = {4{32'hb1000000 + cycle_index}};
                fill_commit_valid = cycle_index < 121 && cycle_index % 17 == 4;
                fill_commit_set = 10'h321; fill_commit_way = 2'd1; fill_commit_tag = 50'h100;
                @(posedge clk); #1;
                if (cycle_index < 6) begin
                    if (lookup_rsp_valid !== 1'b0) $fatal(1, "FAIL early L1 burst response");
                end else begin
                    expected_index = cycle_index - 6;
                    if (lookup_rsp_valid !== expected_valid[expected_index])
                        $fatal(1, "FAIL L1 burst valid/bubble alignment cycle=%0d", cycle_index);
                    if (expected_valid[expected_index]) begin
                        if (lookup_rsp_hit !== 1'b1 || lookup_rsp_data !== expected_data[expected_index] ||
                            lookup_rsp_token !== expected_token[expected_index] ||
                            lookup_rsp_line_addr !== {expected_addr[expected_index][63:4],4'd0} ||
                            lookup_rsp_set !== 10'd0 || lookup_rsp_tag !== expected_addr[expected_index][63:14] ||
                            lookup_rsp_way !== expected_addr[expected_index][15:14] ||
                            lookup_rsp_word !== expected_addr[expected_index][3:2] ||
                            lookup_rsp_byte !== expected_addr[expected_index][1:0])
                            $fatal(1, "FAIL L1 burst payload/token/way alignment cycle=%0d", cycle_index);
                        burst_checks = burst_checks + 1;
                    end
                end
                if (cycle_index >= 7 && expected_valid[cycle_index-7]) begin
                    if (lookup_decode_data !== expected_data[cycle_index-7])
                        $fatal(1, "FAIL L1 decode payload one-edge alignment cycle=%0d", cycle_index);
                    decode_checks = decode_checks + 1;
                end
            end
            @(negedge clk); lookup_valid = 0; fill_write_valid = 0; fill_commit_valid = 0;
            $display("PASS L1 full-rate/bubbled data pipeline responses=%0d decode=%0d with concurrent fills",
                     burst_checks, decode_checks);
        end
    endtask

    // Cancel at every position in the seven-edge lookup pipeline, including
    // the response boundary. Only valid bits need reset/flush; unreset RAM
    // data and freely moving payload must remain unobservable afterwards.
    task check_cancel;
        input integer use_reset;
        input integer phase;
        integer clear_cycles;
        begin
            fill_line(64'd0, 2'd0, 32'h12340000 + phase);
            repeat (4) @(negedge clk);
            lookup_addr = 64'd12; lookup_token = phase % 4; lookup_valid = 1;
            @(negedge clk); lookup_valid = 0;
            repeat (phase) @(negedge clk);
            if (use_reset) resetn = 0; else flush = 1;
            @(negedge clk);
            if (lookup_rsp_valid !== 0) $fatal(1, "FAIL canceled L1 response at boundary");
            resetn = 1; flush = 0;
            clear_cycles = 0;
            while (!ready && clear_cycles < 1100) begin
                @(negedge clk); change_idle_lookup_payload;
                if (lookup_rsp_valid !== 0) $fatal(1, "FAIL canceled L1 response during invalidation");
                clear_cycles = clear_cycles + 1;
            end
            if (!ready) $fatal(1, "FAIL L1 clear did not complete");
            repeat (10) begin
                @(negedge clk); change_idle_lookup_payload;
                if (lookup_rsp_valid !== 0) $fatal(1, "FAIL stale L1 response after invalidation");
            end
            lookup(64'd12, 1'b0, 2'd2, 1'b0);
            repeat (3) @(negedge clk);
            cancellation_checks = cancellation_checks + 1;
        end
    endtask

    task lookup;
        input [63:0] addr;
        input expect_hit;
        input [1:0] token;
        input expect_fast;
        integer response_cycles;
        integer expected_cycles;
        begin
            // Callers explicitly identify the isolated repeated resident line.
            // Every other lookup retains the original exact slow latency;
            // accepting either latency for arbitrary requests would hide
            // reordering or an unexpectedly bypassed update hazard.
            expected_cycles = FAST_LAST_LINE && expect_fast ? 0 : 6;
            @(negedge clk);
            lookup_addr = addr;
            lookup_token = token;
            lookup_valid = 1'b1;
            @(negedge clk);
            lookup_valid = 1'b0;
            change_idle_lookup_payload;
            response_cycles = 0;
            while (!lookup_rsp_valid && response_cycles < 20) begin
                @(negedge clk);
                change_idle_lookup_payload;
                response_cycles = response_cycles + 1;
            end
            // One accepting edge for an eligible idle last-line hit; seven
            // register boundaries for all ordinary requests.
            if (lookup_rsp_valid !== 1'b1 || response_cycles != expected_cycles)
                $fatal(1, "FAIL L1 lookup latency valid=%b cycles=%0d expected=%0d",
                       lookup_rsp_valid, response_cycles, expected_cycles);
            if (expected_cycles == 0)
                serial_fast_checks = serial_fast_checks + 1;
            else
                serial_slow_checks = serial_slow_checks + 1;
            if (lookup_rsp_hit !== expect_hit ||
                lookup_rsp_token !== token ||
                lookup_rsp_line_addr !== {addr[63:4], 4'b0000} ||
                lookup_rsp_set !== addr[SET_INDEX_WIDTH+3:4] ||
                lookup_rsp_tag !== addr[63:SET_INDEX_WIDTH+4] ||
                lookup_rsp_beat !== 2'd0 ||
                lookup_rsp_word !== addr[3:2] ||
                lookup_rsp_byte !== addr[1:0]) begin
                $display("FAIL L1 lookup addr=%h hit=%0d/%0d token=%0d/%0d",
                         addr, lookup_rsp_hit, expect_hit,
                         lookup_rsp_token, token);
                $finish;
            end
        end
    endtask

    task reserve_response_way;
        input [1:0] expected_way;
        begin
            if (lookup_rsp_fill_way != expected_way) begin
                $display("FAIL L1 reservation selected way=%0d expected=%0d",
                         lookup_rsp_fill_way, expected_way);
                $finish;
            end
            selected_way[expected_way] = lookup_rsp_fill_way;
            @(negedge clk);
            reserve_set = lookup_rsp_set;
            reserve_way = lookup_rsp_fill_way;
            reserve_valid = 1'b1;
            @(negedge clk);
            reserve_valid = 1'b0;
        end
    endtask

    task fill_line;
        input [63:0] addr;
        input [1:0] way;
        input [31:0] signature;
        begin
            @(negedge clk);
            fill_write_valid = 1'b1;
            fill_write_set = addr[13:4];
            fill_write_way = way;
            fill_write_beat = 2'd0;
            fill_write_data = {
                signature + 3, signature + 2,
                signature + 1, signature
            };
            @(negedge clk);
            fill_write_valid = 1'b0;
            fill_commit_valid = 1'b1;
            fill_commit_set = addr[13:4];
            fill_commit_way = way;
            fill_commit_tag = addr[63:14];
            @(negedge clk);
            fill_commit_valid = 1'b0;
        end
    endtask

    // A resident A takes the one-edge fast path. B then uses URAM, and
    // the immediately following A must replay the pre-refill snapshot.
    // Replace A after its tag stage sampled that snapshot, but before its
    // URAM read. All three decode sources now carry distinguishable data.
    task check_decode_sources;
        localparam [63:0] A = 64'h0000_2310, B = 64'h0000_6310;
        localparam [127:0] OLD_A = 128'h55555553555555525555555155555550;
        localparam [127:0] LINE_B = 128'hAAAAAAA3AAAAAAA2AAAAAAA1AAAAAAA0;
        localparam [127:0] NEW_A = 128'h89ABCDEF0123456776543210FEDCBA98;
        integer cycle_index;
        reg expect_valid;
        reg [1:0] expect_token;
        reg [127:0] expect_data, previous_data, expected_decode;
        reg previous_valid, decode_known;
        begin
            fill_line(A, 2'd0, OLD_A[31:0]);
            fill_line(B, 2'd1, LINE_B[31:0]);
            lookup(A, 1'b1, 2'd2, 1'b0);
            repeat (4) @(negedge clk);
            previous_valid = 0;
            decode_known = 0;
            for (cycle_index = 0; cycle_index <= 9; cycle_index = cycle_index + 1) begin
                @(negedge clk);
                lookup_valid = cycle_index <= 2;
                lookup_addr = cycle_index == 1 ? B : A;
                lookup_token = cycle_index[1:0];
                if (!lookup_valid) change_idle_lookup_payload;
                reserve_valid = cycle_index == 4;
                reserve_set = A[13:4]; reserve_way = 0;
                fill_write_valid = cycle_index == 5;
                fill_write_set = A[13:4]; fill_write_way = 0;
                fill_write_data = NEW_A;
                fill_commit_valid = cycle_index == 6;
                fill_commit_set = A[13:4]; fill_commit_way = 0;
                fill_commit_tag = A[63:14];
                @(posedge clk); #1;
                case (cycle_index)
                    0: begin expect_valid = 1; expect_data = OLD_A; expect_token = 0; end
                    7: begin expect_valid = 1; expect_data = LINE_B; expect_token = 1; end
                    8: begin expect_valid = 1; expect_data = OLD_A; expect_token = 2; end
                    default: expect_valid = 0;
                endcase
                if (lookup_rsp_valid !== expect_valid ||
                    (expect_valid && (lookup_rsp_hit !== 1'b1 ||
                                      lookup_rsp_data !== expect_data ||
                                      lookup_rsp_token !== expect_token)))
                    $fatal(1, "FAIL fast/URAM/replay overlap cycle=%0d got=%h expected=%h",
                           cycle_index, lookup_rsp_data, expect_data);
                if (previous_valid) begin
                    expected_decode = previous_data;
                    decode_known = 1;
                end
                if (decode_known && lookup_decode_data !== expected_decode)
                    $fatal(1, "FAIL fast/URAM/replay decode cycle=%0d", cycle_index);
                previous_valid = expect_valid;
                previous_data = expect_data;
            end
            lookup(A, 1'b1, 2'd0, 1'b0);
            if (lookup_rsp_data !== NEW_A)
                $fatal(1, "FAIL lookup after replacement got=%h expected=%h", lookup_rsp_data, NEW_A);
            $display("PASS ordered fast, URAM, replay decode with overlapping replacement");
        end
    endtask

    // Fill all seven ordinary stages and keep issuing misses while the first
    // responses retire. Probe the resident line on either side of the drain.
    task check_fast_after_drain;
        localparam [63:0] RESIDENT = 64'h0910, MISS = 64'h0a20;
        localparam [127:0] DATA = 128'h12500003125000021250000112500000;
        localparam integer MISSES = 12;
        integer gap, cycle_index, probe_cycle, response_cycle, expected_source;
        reg fast;
        begin
            fill_line(RESIDENT, 2'd0, DATA[31:0]);
            lookup(RESIDENT, 1'b1, 2'd2, 1'b0);
            repeat (4) @(negedge clk);
            for (gap = 0; gap <= 8; gap = gap + 1) begin
                probe_cycle = MISSES + gap;
                fast = gap >= 7;
                response_cycle = probe_cycle + (fast ? 0 : 6);
                for (cycle_index = 0; cycle_index <= response_cycle + 2;
                     cycle_index = cycle_index + 1) begin
                    @(negedge clk);
                    lookup_addr = cycle_index < MISSES ? MISS : RESIDENT;
                    lookup_token = cycle_index[1:0];
                    lookup_valid = cycle_index < MISSES || cycle_index == probe_cycle ||
                        (fast && cycle_index == probe_cycle + 1);
                    if (!lookup_valid) change_idle_lookup_payload;
                    @(posedge clk); #1;

                    expected_source = -1;
                    if (cycle_index >= 6 && cycle_index < MISSES + 6)
                        expected_source = cycle_index - 6;
                    if (cycle_index == response_cycle ||
                        (fast && cycle_index == response_cycle + 1))
                        expected_source = fast ? cycle_index : probe_cycle;
                    if (lookup_rsp_valid !== (expected_source >= 0))
                        $fatal(1, "L1 drain: gap=%0d cycle=%0d valid=%b", gap, cycle_index, lookup_rsp_valid);
                    if (expected_source >= 0 &&
                        (lookup_rsp_token !== expected_source[1:0] ||
                         lookup_rsp_hit !== (expected_source >= MISSES) ||
                         lookup_rsp_line_addr !== (expected_source < MISSES ? MISS : RESIDENT) ||
                         (expected_source >= MISSES && lookup_rsp_data !== DATA)))
                        $fatal(1, "L1 drain: gap=%0d cycle=%0d response for input %0d", gap, cycle_index, expected_source);
                end
            end
            $display("PASS L1 fast replay after full ordinary pipeline: drain gaps 0..8");
        end
    endtask

    // Exercise every byte of a warmed line as one-edge responses. Change
    // the tap token independently of the word, including across idle edges.
    task check_fast_payload;
        input integer use_reset;
        localparam [63:0] LINE = 64'h8d30;
        localparam [127:0] DATA = 128'hd0a00003d0a00002d0a00001d0a00000;
        integer cycle_index;
        reg [3:0] offset;
        reg [1:0] token;
        reg valid;
        begin
            fill_line(LINE, 2'd1, DATA[31:0]);
            lookup(LINE, 1'b1, 2'd0, 1'b0);
            repeat (4) @(negedge clk);
            offset = 0;
            for (cycle_index = 0; cycle_index < 19; cycle_index = cycle_index + 1) begin
                @(negedge clk);
                valid = cycle_index % 5 != 4;
                token = cycle_index[3:2] ^ cycle_index[1:0];
                lookup_valid = valid;
                lookup_addr = LINE + offset;
                lookup_token = token;
                if (!valid) change_idle_lookup_payload;
                @(posedge clk); #1;
                // The request bus may change before the consumer samples
                // the response at the next edge.
                lookup_addr = ~lookup_addr;
                lookup_token = ~lookup_token;
                #1;
                if (lookup_rsp_valid !== valid ||
                    (valid && (lookup_rsp_hit !== 1'b1 || lookup_rsp_token !== token ||
                               lookup_rsp_word !== offset[3:2] || lookup_rsp_byte !== offset[1:0] ||
                               lookup_rsp_line_addr !== LINE || lookup_rsp_data !== DATA)))
                    $fatal(1, "FAIL L1 fast payload cycle=%0d offset=%h token=%d", cycle_index, offset, token);
                if (valid) offset = offset + 4'd5;
            end

            // Present another eligible request as cancellation takes effect.
            @(negedge clk);
            lookup_addr = LINE; lookup_token = 0;
            if (use_reset) resetn = 0; else flush = 1;
            @(negedge clk);
            if (lookup_rsp_valid !== 1'b0) $fatal(1, "FAIL L1 fast response across reset/flush");
            lookup_valid = 0; resetn = 1; flush = 0;
            while (!ready) begin
                @(negedge clk);
                if (lookup_rsp_valid !== 1'b0) $fatal(1, "FAIL L1 canceled fast request escaped");
            end
            lookup(LINE, 1'b0, 2'd1, 1'b0);
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        @(negedge clk);
        resetn = 1'b1;
        while (!ready) begin
            @(negedge clk);
            change_idle_lookup_payload;
            if (lookup_rsp_valid !== 1'b0) begin
                $display("FAIL L1 idle lookup became visible during reset clear");
                $finish;
            end
        end

        // Four lines share set zero. Reservations must consume four distinct
        // ways even though no fill has completed yet.
        for (line_index = 0; line_index < 4;
             line_index = line_index + 1) begin
            line_addr = line_index * 64'h0000_0000_0000_4000;
            lookup(line_addr, 1'b0, line_index[1:0], 1'b0);
            reserve_response_way(line_index[1:0]);
        end

        for (line_index = 0; line_index < 4;
             line_index = line_index + 1) begin
            line_addr = line_index * 64'h0000_0000_0000_4000;
            fill_line(line_addr, selected_way[line_index],
                      32'h1000_0000 + line_index * 32'h1000);
        end

        for (line_index = 0; line_index < 4;
             line_index = line_index + 1) begin
            line_addr = line_index * 64'h0000_0000_0000_4000;
            lookup(line_addr + 64'd12, 1'b1, line_index[1:0], 1'b0);
            if (lookup_rsp_data[127:96] !=
                32'h1000_0003 + line_index * 32'h1000) begin
                $display("FAIL L1 data way=%0d got=%08x",
                         line_index, lookup_rsp_data[127:96]);
                $finish;
            end
            if (lookup_rsp_data[31:0] !=
                32'h1000_0000 + line_index * 32'h1000) begin
                $display("FAIL L1 low bank way=%0d got=%08x",
                         line_index, lookup_rsp_data[31:0]);
                $finish;
            end
        end

        // The isolated repeated line must take the one-edge ordered fast
        // path. Characterization with FAST_LAST_LINE=0 instead requires the
        // old seven-edge replay path; neither mode accepts arbitrary latency.
        repeat (4) @(posedge clk);
        replay_count_before = replay_response_count;
        lookup(64'h0000_0000_0000_c00c, 1'b1, 2'd3, 1'b1);
        if (lookup_rsp_data[127:96] != 32'h1000_3003) begin
            $display("FAIL L1 replay data got=%08x expected=10003003",
                     lookup_rsp_data[127:96]);
            $finish;
        end
        @(posedge clk);
        #1;
        if (replay_response_count != replay_count_before + (FAST_LAST_LINE ? 0 : 1)) begin
            $display("FAIL L1 repeated-line path before=%0d after=%0d fast-mode=%0d",
                     replay_count_before, replay_response_count, FAST_LAST_LINE);
            $finish;
        end

        lookup(64'h0000_0000_0001_0000, 1'b0, 2'd0, 1'b0);
        if (lookup_rsp_fill_way != 2'd0) begin
            $display("FAIL L1 round-robin victim=%0d expected=0",
                     lookup_rsp_fill_way);
            $finish;
        end

        repeat (3) @(negedge clk);
        check_burst();

        // Leave the physical read address on way 0, then replace that word
        // during an idle interval. The continuously read URAM may collide
        // with its fill port, but no bubble may become a response or poison
        // the first accepted lookup after reservation/fill/commit.
        lookup(64'd12, 1'b1, 2'd0, 1'b0);
        @(negedge clk); reserve_valid = 1; reserve_set = 0; reserve_way = 0;
        @(negedge clk); reserve_valid = 0;
        fill_line(64'd0, 2'd0, 32'habcd9000);
        repeat (4) @(negedge clk);
        lookup(64'd12, 1'b1, 2'd1, 1'b0);
        if (lookup_rsp_data !== 128'habcd9003abcd9002abcd9001abcd9000)
            $fatal(1, "FAIL L1 idle read/fill collision leaked stale data");

        if (FAST_LAST_LINE) begin
            check_decode_sources();
            check_fast_after_drain();
            check_fast_payload(0);
            check_fast_payload(1);
            $display("PASS L1 one-edge fast token and all 16 byte offsets with bubbles, flush and reset");
        end

        // Cancel a lookup after admission, then keep toggling unaccepted
        // payload throughout invalidation. No stale response may escape.
        repeat (2) @(negedge clk);
        lookup_addr = 64'h0000_0000_0000_c00c;
        lookup_token = 2'd3;
        lookup_valid = 1'b1;
        @(negedge clk);
        lookup_valid = 1'b0;
        flush = 1'b1;
        change_idle_lookup_payload;
        @(negedge clk);
        flush = 1'b0;
        while (!ready) begin
            @(negedge clk);
            change_idle_lookup_payload;
            if (lookup_rsp_valid !== 1'b0) begin
                $display("FAIL L1 canceled lookup escaped during flush clear");
                $finish;
            end
        end
        for (idle_cycle = 0; idle_cycle < 10; idle_cycle = idle_cycle + 1) begin
            @(negedge clk);
            change_idle_lookup_payload;
            if (lookup_rsp_valid !== 1'b0) begin
                $display("FAIL L1 idle payload produced a response after flush");
                $finish;
            end
        end
        lookup(64'h0000_0000_0000_c00c, 1'b0, 2'd2, 1'b0);

        repeat (3) @(negedge clk);
        for (cancel_kind=0; cancel_kind<2; cancel_kind=cancel_kind+1)
            for (cancel_phase=0; cancel_phase<7; cancel_phase=cancel_phase+1)
                check_cancel(cancel_kind, cancel_phase);
        $display("PASS L1 reset/flush cancellation at every pipeline phase: %0d cases", cancellation_checks);

        if ((FAST_LAST_LINE && serial_fast_checks != 1) ||
            (!FAST_LAST_LINE && serial_fast_checks != 0) ||
            serial_slow_checks < 20 || response_decode_checks < burst_checks)
            $fatal(1, "FAIL L1 latency/decode coverage slow=%0d fast=%0d decode=%0d",
                   serial_slow_checks, serial_fast_checks, response_decode_checks);
        $display("PASS L1 exact ordinary/last-line latency slow=%0d fast=%0d decode=%0d",
                 serial_slow_checks, serial_fast_checks, response_decode_checks);

        $display("PASS four-way 64 KiB 128-bit texture L1 reservations and residency");
        $finish;
    end

    initial begin
        repeat (30000) @(posedge clk);
        $fatal(1, "FAIL L1 regression watchdog");
    end
endmodule
