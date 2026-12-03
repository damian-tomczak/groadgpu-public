`timescale 1ns / 1ps

// Reuse the complete request/data/error/flush scenarios and independent color
// reference. These observers additionally check the lookup interface itself.
module tb_mygpu_fury_selected_tap;
    tb_mygpu_fury_texture_overlap scenario();

    wire lookup_valid = scenario.dut.l1_lookup_valid;
    wire [31:0] lookup_addr = scenario.dut.l1_lookup_addr;
    wire [2:0] lookup_index = scenario.dut.lookup_issue_index;
    wire [1:0] lookup_token = scenario.dut.l1_store.lookup_token;
    wire raw_response_valid = scenario.dut.l1_raw_rsp_valid;
    wire fast_accept = scenario.dut.l1_store.fast_lookup_accept;

    reg [31:0] issued_addr [0:16383];
    reg [1:0] issued_token [0:16383];
    reg [1:0] issued_slot [0:16383];
    reg [1:0] issued_pixel [0:16383];
    integer issued_write = 0;
    integer issued_read = 0;
    integer lookups = 0;
    integer responses = 0;
    integer linear_lookups = 0;
    integer nearest_lookups = 0;
    integer tap_count [0:3];
    integer replay_windows = 0;
    integer fast_responses = 0;
    integer sparse_requests = 0;
    integer request_stalls = 0;
    integer lookup_wait_cycles = 0;
    integer memory_stalls = 0;
    integer flush_cycles = 0;
    integer reset_cycles = 0;
    reg previous_fast_accept = 0;
    reg [1:0] previous_fast_token = 0;
    reg [31:0] previous_fast_addr = 0;

    initial begin
        for (integer tap = 0; tap < 4; tap++) tap_count[tap] = 0;
    end

    always @(posedge scenario.clk) begin
        if (!scenario.resetn || scenario.flush) begin
            issued_write = 0;
            issued_read = 0;
            previous_fast_accept = 0;
            if (!scenario.resetn) reset_cycles++;
            if (scenario.flush) flush_cycles++;
        end else begin
            if (scenario.req_valid && !scenario.req_ready) request_stalls++;
            if (scenario.req_valid && scenario.req_ready &&
                scenario.req_mask != 0 && scenario.req_mask != 4'hf)
                sparse_requests++;
            if (scenario.mem_read_req && !scenario.mem_read_grant)
                memory_stalls++;
            if (scenario.dut.backend_state == scenario.dut.BACKEND_LOOKUP &&
                !lookup_valid)
                lookup_wait_cycles++;

            // Last-line forwarding retains its existing next-edge response.
            if (previous_fast_accept) begin
                if (scenario.dut.l1_store.fast_response_valid !== 1'b1 ||
                    raw_response_valid !== 1'b1 ||
                    scenario.dut.l1_raw_rsp_token !== previous_fast_token ||
                    scenario.dut.l1_raw_rsp_line_addr !==
                        {previous_fast_addr[31:4], 4'd0})
                    $fatal(1, "Selected-tap register delayed or changed a fast L1 response");
                fast_responses++;
            end

            if (raw_response_valid) begin
                if (issued_read == issued_write)
                    $fatal(1, "Selected-tap response has no issued lookup");
                if (scenario.dut.l1_raw_rsp_token !== issued_token[issued_read] ||
                    scenario.dut.l1_raw_rsp_line_addr !==
                        {issued_addr[issued_read][31:4], 4'd0} ||
                    scenario.dut.l1_raw_rsp_word !== issued_addr[issued_read][3:2] ||
                    scenario.dut.l1_raw_rsp_byte !== issued_addr[issued_read][1:0] ||
                    scenario.dut.active_slot !== issued_slot[issued_read] ||
                    scenario.dut.active_pixel !== issued_pixel[issued_read])
                    $fatal(1, "Selected-tap response changed lookup order/address/context at %0d", issued_read);
                issued_read++;
                responses++;
            end

            if (scenario.dut.backend_state == scenario.dut.BACKEND_WAIT_MISS &&
                scenario.dut.memory_miss_done_q) begin
                if (issued_read != issued_write)
                    $fatal(1, "Selected-tap miss replay started before older lookups drained");
                replay_windows++;
            end

            if (lookup_valid) begin
                if (scenario.dut.l1_ready !== 1'b1 || lookup_index >=
                    (scenario.dut.active_linear ? 3'd4 : 3'd1))
                    $fatal(1, "Selected-tap lookup issued outside its valid window");
                if (lookup_addr !== scenario.dut.active_addr[lookup_index[1:0]] ||
                    lookup_token !== lookup_index[1:0])
                    $fatal(1, "Selected-tap lookup mismatch index=%0d addr=%h expected=%h token=%0d",
                           lookup_index, lookup_addr,
                           scenario.dut.active_addr[lookup_index[1:0]], lookup_token);
                if (issued_write == 16384)
                    $fatal(1, "Selected-tap scoreboard capacity exhausted");
                issued_addr[issued_write] = lookup_addr;
                issued_token[issued_write] = lookup_token;
                issued_slot[issued_write] = scenario.dut.active_slot;
                issued_pixel[issued_write] = scenario.dut.active_pixel;
                issued_write++;
                lookups++;
                tap_count[lookup_index[1:0]]++;
                if (scenario.dut.active_linear) linear_lookups++;
                else nearest_lookups++;
            end
            previous_fast_accept = fast_accept;
            previous_fast_token = lookup_token;
            previous_fast_addr = lookup_addr;
        end
    end

    final begin
        if (issued_read != issued_write || linear_lookups == 0 ||
            nearest_lookups == 0 || replay_windows == 0 ||
            fast_responses == 0 || sparse_requests == 0 ||
            request_stalls == 0 || lookup_wait_cycles == 0 ||
            memory_stalls == 0 || flush_cycles == 0 || reset_cycles == 0 ||
            tap_count[0] == 0 || tap_count[1] == 0 ||
            tap_count[2] == 0 || tap_count[3] == 0)
            $fatal(1, "Selected-tap scenarios did not cover issue/replay/nearest/fast/stalls/flush/reset");
        $display("PASS Fury selected-tap lookup lookups=%0d responses=%0d linear=%0d nearest=%0d replays=%0d fast=%0d sparse=%0d req_stalls=%0d lookup_wait=%0d memory_stalls=%0d flush=%0d reset=%0d taps=%0d,%0d,%0d,%0d",
                 lookups, responses, linear_lookups, nearest_lookups,
                 replay_windows, fast_responses, sparse_requests,
                 request_stalls, lookup_wait_cycles, memory_stalls,
                 flush_cycles, reset_cycles, tap_count[0], tap_count[1],
                 tap_count[2], tap_count[3]);
    end
endmodule
