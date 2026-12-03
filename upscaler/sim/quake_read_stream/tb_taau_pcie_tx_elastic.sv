`timescale 1ns/1ps

module tb_taau_pcie_tx_elastic;
    reg clk = 0;
    always #5 clk = ~clk;

    reg reset = 1;
    reg link_up = 0;
    reg s_sop = 0;
    reg s_eop = 0;
    reg [7:0] s_valid = 0;
    reg [255:0] s_data = 0;
    wire s_wait;
    wire m_sop;
    wire m_eop;
    wire [7:0] m_valid;
    wire [255:0] m_data;
    wire mux_link_up;
    reg m_wait = 1;

`ifdef NEGATIVE_BYPASS
    // Deliberately remove the register boundary to check regression sensitivity.
    assign s_wait = reset || !link_up || m_wait;
    assign {m_sop, m_eop, m_valid, m_data} =
        reset || !link_up ? 266'd0 : {s_sop, s_eop, s_valid, s_data};
    reg bypass_mux_link_up;
    always @(posedge clk)
        if (reset)
            bypass_mux_link_up <= 0;
        else if (link_up)
            bypass_mux_link_up <= 1;
    assign mux_link_up = bypass_mux_link_up;
`else
    taau_pcie_tx_elastic dut (
        .clk(clk), .reset(reset), .link_up(link_up),
        .s_sop(s_sop), .s_eop(s_eop), .s_valid(s_valid), .s_data(s_data),
        .s_wait(s_wait),
        .m_sop(m_sop), .m_eop(m_eop), .m_valid(m_valid), .m_data(m_data),
        .m_wait(m_wait), .mux_link_up(mux_link_up)
    );
`endif

    // Store accepted source beats independently of the DUT storage or pointers.
    reg [265:0] expected [0:65535];
    integer expected_read = 0;
    integer expected_write = 0;
    integer occupancy = 0;
    integer transitions [0:2][0:2];
    integer mask_seen [1:255];
    integer cycles = 0;
    integer input_beats = 0;
    integer output_beats = 0;
    integer canceled_beats = 0;
    integer simultaneous = 0;
    integer stalled_cycles = 0;
    integer full_pop_rejections = 0;
    integer reset_empty = 0;
    integer reset_one = 0;
    integer reset_full = 0;
    integer linkdown_cycles = 0;
    integer linkdown_full = 0;
    integer link_resumes = 0;
    integer mux_startups = 0;
    integer mux_held_linkdown = 0;
    integer mux_prelink_down = 0;
    integer mux_reset_clears = 0;
    integer bit_stall_checks = 0;
    integer throughput_checks = 0;
    integer packet_count = 0;
    integer random_cycles = 0;
    integer storage_reset_cases = 0;
    integer storage_link_cases = 0;
    integer storage_paused_masks = 0;
    integer storage_invalid_x_checks = 0;
    integer storage_release_checks = 0;
    integer group_boundary_checks = 0;
    integer group_full_checks = 0;
    integer group_stalled_checks = 0;
    integer group_simultaneous_checks = 0;
    integer group_boundary_bits [0:8];
    reg [4:0] group_bank_mask [0:1];
    reg [8:0] group_boundary_bank_mask [0:1];
    integer trace;
    integer old_occupancy;
    integer i;
    integer j;
    reg last_push;
    reg last_pop;
    reg previous_link = 0;
    reg mux_seen = 0;
    reg mux_model_initialized = 0;
    reg [265:0] input_beat;
    reg [265:0] output_beat;
    reg expected_wait;

    task automatic check_outputs;
        reg [265:0] wanted;
        begin
            expected_wait = reset || !link_up || occupancy == 2;
            if (s_wait !== expected_wait)
                $fatal(1, "INPUT_WAIT_MISMATCH cycle=%0d used=%0d wait=%b expected=%b raw_wait=%b",
                    cycles, occupancy, s_wait, expected_wait, m_wait);
            if (mux_model_initialized && mux_link_up !== mux_seen)
                $fatal(1, "MUX_LINK_EPOCH_MISMATCH cycle=%0d physical=%b reset=%b got=%b expected=%b",
                    cycles, link_up, reset, mux_link_up, mux_seen);
            if (!reset && link_up && occupancy != 0) begin
                wanted = expected[expected_read];
                if ({m_sop, m_eop, m_valid, m_data} !== wanted)
                    $fatal(1, "OUTPUT_BEAT_MISMATCH cycle=%0d used=%0d got=%h expected=%h",
                        cycles, occupancy, {m_sop, m_eop, m_valid, m_data}, wanted);
            end else begin
                // Unreset payload registers may contain stale or unknown data.
                // Only framing and the valid mask describe an inactive output.
                if ({m_sop, m_eop, m_valid} !== 10'd0)
                    $fatal(1, "INACTIVE_OUTPUT_VALID cycle=%0d", cycles);
            end
        end
    endtask

    task automatic payload_group_contract;
        integer bank;
        integer boundary_index;
        integer bit_index;
        integer check_index;
        reg [265:0] original;
        reg [265:0] variant;
        reg [265:0] replacement;
        reg [265:0] rejected;
        begin
            original = {2'b11, 8'hff, {256{1'b1}}};
            rejected = {2'b00, 8'h81, 256'd0};
            for (bank = 0; bank < 2; bank = bank + 1) begin
                for (boundary_index = 0; boundary_index < 9;
                     boundary_index = boundary_index + 1) begin
                    bit_index = group_boundary_bits[boundary_index];
                    prepare_storage_state(0, bank, 50000 + bank * 100 + boundary_index);
                    variant = original;
                    variant[bit_index] = 0;
                    send_beat(variant, 1);
                    send_beat(original, 1);
                    group_bank_mask[bank][bit_index / 64] = 1;
                    group_boundary_bank_mask[bank][boundary_index] = 1;
                    group_boundary_checks = group_boundary_checks + 1;

                    for (check_index = 0; check_index < 3; check_index = check_index + 1) begin
                        active_step(rejected, 1);
                        if (occupancy != 2 || last_push || last_pop)
                            $fatal(1, "GROUP_FULL_PRESERVATION");
                        group_full_checks = group_full_checks + 1;
                    end
                    active_step(rejected, 0);
                    if (last_push || !last_pop || occupancy != 1)
                        $fatal(1, "GROUP_FULL_POP_REJECTION");

                    replacement = original;
                    active_step(replacement, 0);
                    if (!last_push || !last_pop || occupancy != 1)
                        $fatal(1, "GROUP_SIMULTANEOUS_PUSH_POP");
                    group_simultaneous_checks = group_simultaneous_checks + 1;
                    for (check_index = 0; check_index < 2; check_index = check_index + 1) begin
                        active_step(266'd0, 1);
                        if (occupancy != 1 || last_push || last_pop)
                            $fatal(1, "GROUP_STALLED_PRESERVATION");
                        group_stalled_checks = group_stalled_checks + 1;
                    end
                    drain;
                end
            end
        end
    endtask

    always @(posedge clk) begin
        cycles = cycles + 1;
        check_outputs;
        old_occupancy = occupancy;
        last_push = !reset && link_up && (|s_valid) && !s_wait;
        last_pop = !reset && link_up && (|m_valid) && !m_wait;
        input_beat = {s_sop, s_eop, s_valid, s_data};
        output_beat = {m_sop, m_eop, m_valid, m_data};
        if (reset) begin
            if (mux_seen)
                mux_reset_clears = mux_reset_clears + 1;
            mux_seen = 0;
            mux_model_initialized = 1;
            case (occupancy)
                0: reset_empty = reset_empty + 1;
                1: reset_one = reset_one + 1;
                2: reset_full = reset_full + 1;
            endcase
            canceled_beats = canceled_beats + occupancy;
            expected_read = 0;
            expected_write = 0;
            occupancy = 0;
            $fdisplay(trace, "%0d,reset,0,0,000,0", cycles);
        end else begin
            if (link_up && !mux_seen) begin
                mux_seen = 1;
                mux_startups = mux_startups + 1;
            end
            if (!link_up) begin
                linkdown_cycles = linkdown_cycles + 1;
                if (mux_seen)
                    mux_held_linkdown = mux_held_linkdown + 1;
                else
                    mux_prelink_down = mux_prelink_down + 1;
                if (occupancy == 2)
                    linkdown_full = linkdown_full + 1;
            end
            if (link_up && !previous_link)
                link_resumes = link_resumes + 1;
            if (link_up && occupancy != 0 && m_wait)
                stalled_cycles = stalled_cycles + 1;
            if (last_pop) begin
                if (occupancy == 0 || output_beat !== expected[expected_read])
                    $fatal(1, "ACCEPTED_BEAT_MISMATCH cycle=%0d", cycles);
                $fdisplay(trace, "%0d,output,%0d,%0d,%02h,%064h", cycles,
                    m_sop, m_eop, m_valid, m_data);
                expected_read = expected_read + 1;
                output_beats = output_beats + 1;
            end
            if (last_push) begin
                if (expected_write == 65536)
                    $fatal(1, "SCOREBOARD_CAPACITY");
                expected[expected_write] = input_beat;
                expected_write = expected_write + 1;
                input_beats = input_beats + 1;
                mask_seen[s_valid] = mask_seen[s_valid] + 1;
                $fdisplay(trace, "%0d,input,%0d,%0d,%02h,%064h", cycles,
                    s_sop, s_eop, s_valid, s_data);
            end
            if (last_push && last_pop)
                simultaneous = simultaneous + 1;
            if (old_occupancy == 2 && last_pop && (|s_valid)) begin
                if (last_push)
                    $fatal(1, "FULL_POP_ACCEPTED_INPUT");
                full_pop_rejections = full_pop_rejections + 1;
            end
            occupancy = occupancy + last_push - last_pop;
            if (occupancy < 0 || occupancy > 2)
                $fatal(1, "SCOREBOARD_OCCUPANCY used=%0d", occupancy);
            transitions[old_occupancy][occupancy] =
                transitions[old_occupancy][occupancy] + 1;
        end
        previous_link = link_up;
        #1;
        check_outputs;
    end

    task automatic step(
        input reset_value,
        input link_value,
        input [265:0] beat,
        input wait_value
    );
        begin
            @(negedge clk);
            reset = reset_value;
            link_up = link_value;
            {s_sop, s_eop, s_valid, s_data} = beat;
            m_wait = wait_value;
            // Combinational input changes must never bypass the stored output.
            #1;
            check_outputs;
            @(posedge clk);
            #2;
        end
    endtask

    task automatic active_step(input [265:0] beat, input wait_value);
        step(0, 1, beat, wait_value);
    endtask

    task automatic empty_cycles(input integer count, input wait_value);
        integer cycle_index;
        begin
            for (cycle_index = 0; cycle_index < count; cycle_index = cycle_index + 1)
                active_step(266'd0, wait_value);
        end
    endtask

    task automatic drain;
        integer guard;
        begin
            guard = 0;
            while (occupancy != 0) begin
                active_step(266'd0, 0);
                guard = guard + 1;
                if (guard > 3)
                    $fatal(1, "DRAIN_TIMEOUT");
            end
            empty_cycles(1, 0);
        end
    endtask

    function automatic [255:0] pattern(input integer identity);
        integer lane;
        begin
            for (lane = 0; lane < 8; lane = lane + 1)
                pattern[lane*32 +: 32] = 32'hc1000000 ^ (identity * 32'h10213) ^
                    (lane * 32'h01020408);
        end
    endfunction

    function automatic [265:0] beat_value(
        input sop, input eop, input [7:0] mask, input integer identity
    );
        beat_value = {sop, eop, mask, pattern(identity)};
    endfunction

    task automatic send_beat(input [265:0] beat, input wait_value);
        integer guard;
        begin
            guard = 0;
            active_step(beat, wait_value);
            while (!last_push) begin
                active_step(beat, wait_value);
                guard = guard + 1;
                if (guard > 8)
                    $fatal(1, "SOURCE_ADMISSION_TIMEOUT");
            end
        end
    endtask

    task automatic prepare_storage_state(
        input integer wanted_occupancy,
        input integer pointer_phase,
        input integer identity
    );
        integer entry;
        begin
            step(1, 1, beat_value(1, 1, 8'hff, identity), 1);
            active_step(266'd0, 1);
            if (pointer_phase != 0) begin
                send_beat(beat_value(1, 1, 8'h80, identity + 1), 1);
                drain;
            end
            for (entry = 0; entry < wanted_occupancy; entry = entry + 1)
                send_beat(beat_value(entry == 0, entry == wanted_occupancy - 1,
                    entry == 0 ? 8'hf0 : 8'h81, identity + 2 + entry), 1);
            if (occupancy != wanted_occupancy)
                $fatal(1, "STORAGE_PREPARATION_OCCUPANCY");
        end
    endtask

    task automatic storage_reset_link_contract;
        integer wanted_occupancy;
        integer pointer_phase;
        integer mask;
        integer identity;
        begin
            for (wanted_occupancy = 0; wanted_occupancy <= 2;
                 wanted_occupancy = wanted_occupancy + 1) begin
                for (pointer_phase = 0; pointer_phase < 2;
                     pointer_phase = pointer_phase + 1) begin
                    identity = 40000 + wanted_occupancy * 2000 + pointer_phase * 1000;
                    prepare_storage_state(wanted_occupancy, pointer_phase, identity);
                    for (mask = 0; mask < 256; mask = mask + 1) begin
                        step(0, 0, beat_value(mask[0], mask[1], mask[7:0],
                            identity + 10 + mask), mask[2]);
                        storage_paused_masks = storage_paused_masks + 1;
                    end
                    // Returning with no input transfer must expose the retained
                    // head before a new accepted beat replaces free-bank data.
                    active_step({2'bxx, 8'd0, {256{1'bx}}}, 1);
                    storage_invalid_x_checks = storage_invalid_x_checks + 1;
                    send_beat(beat_value(1, 1, 8'h5a, identity + 300), 0);
                    drain;
                    storage_link_cases = storage_link_cases + 1;
                    storage_release_checks = storage_release_checks + 1;

                    prepare_storage_state(wanted_occupancy, pointer_phase, identity + 400);
                    for (mask = 0; mask < 256; mask = mask + 1) begin
                        step(1, mask[0], beat_value(mask[1], mask[2], mask[7:0],
                            identity + 410 + mask), mask[3]);
                        storage_paused_masks = storage_paused_masks + 1;
                    end
                    step(1, 0, {266{1'bx}}, 0);
                    step(0, 0, {266{1'bx}}, 1);
                    active_step({2'bxx, 8'd0, {256{1'bx}}}, 1);
                    storage_invalid_x_checks = storage_invalid_x_checks + 1;
                    send_beat(beat_value(1, 1, 8'ha5, identity + 700), 1);
                    drain;
                    storage_reset_cases = storage_reset_cases + 1;
                    storage_release_checks = storage_release_checks + 1;
                end
            end
        end
    endtask

    // These raw TLP fields exercise actual header and payload bit positions.
    task automatic send_packet(input integer kind, input integer identity);
        reg [255:0] header;
        integer payload_index;
        integer packet_length;
        begin
            header = pattern(identity);
            case (kind)
                0: header[255:160] = {32'h00000020, 32'h030017ff, 32'h12567000};
                1: header[255:128] = {32'h20000010, 32'h030018ff,
                    32'h00000001, 32'h23456000};
                2: header[255:160] = {32'h4a000009, 32'h03000024, 32'h02001900};
                3: header[255:128] = {32'h60000011, 32'h03001aff,
                    32'h00000002, 32'h34567000};
            endcase
            if (kind < 2) begin
                send_beat({1'b1, 1'b1, kind == 0 ? 8'he0 : 8'hf0, header}, 0);
            end else begin
                packet_length = kind == 2 ? 2 : 3;
                send_beat({1'b1, 1'b0, 8'hff, header}, 0);
                empty_cycles(19, 1);
                for (payload_index = 1; payload_index < packet_length;
                     payload_index = payload_index + 1)
                    send_beat(beat_value(0, payload_index == packet_length - 1,
                        payload_index == packet_length - 1 ? 8'hfe : 8'hff,
                        identity + payload_index), 0);
                empty_cycles(23, 1);
            end
            packet_count = packet_count + 1;
        end
    endtask

    reg [265:0] first;
    reg [265:0] second;
    reg [265:0] third;
    reg [265:0] bit_variant;
    reg [265:0] pending_beat;
    reg pending = 0;
    reg packet_open = 0;
    reg generated_eop;
    reg [31:0] rng = 32'h91e10da5;
    integer random_index;
    integer masks;
    integer transitions_covered;

    function automatic [31:0] next_random(input [31:0] value);
        reg [31:0] next_value;
        begin
            next_value = value ^ (value << 13);
            next_value = next_value ^ (next_value >> 17);
            next_random = next_value ^ (next_value << 5);
        end
    endfunction

    initial begin
        trace = $fopen("accepted.csv", "w");
        if (trace == 0)
            $fatal(1, "TRACE_OPEN_FAILED");
        $fdisplay(trace, "cycle,event,sop,eop,valid,data");
        for (i = 0; i < 3; i = i + 1)
            for (j = 0; j < 3; j = j + 1)
                transitions[i][j] = 0;
        for (i = 1; i < 256; i = i + 1)
            mask_seen[i] = 0;
        group_boundary_bits[0] = 63;
        group_boundary_bits[1] = 64;
        group_boundary_bits[2] = 127;
        group_boundary_bits[3] = 128;
        group_boundary_bits[4] = 191;
        group_boundary_bits[5] = 192;
        group_boundary_bits[6] = 255;
        group_boundary_bits[7] = 256;
        group_boundary_bits[8] = 265;
        for (i = 0; i < 2; i = i + 1) begin
            group_bank_mask[i] = 0;
            group_boundary_bank_mask[i] = 0;
        end

        step(1, 0, 266'd0, 1);
        repeat (3) step(0, 0, 266'd0, 1);
        step(0, 1, 266'd0, 1);
        empty_cycles(31, 1);
        storage_reset_link_contract;
        payload_group_contract;
        first = beat_value(1, 1, 8'he0, 1);
        second = beat_value(1, 1, 8'hf0, 2);
        third = beat_value(1, 1, 8'hff, 3);
        send_beat(first, 1);
        empty_cycles(37, 1);
        send_beat(second, 1);
        empty_cycles(11, 1);
        // Full at the start of the edge rejects input even when output pops.
        active_step(third, 0);
        if (last_push || !last_pop || occupancy != 1)
            $fatal(1, "FULL_FIRST_POP_CONTRACT");
        active_step(third, 0);
        if (!last_push || !last_pop || occupancy != 1)
            $fatal(1, "SIMULTANEOUS_PUSH_POP_CONTRACT");
        drain;

        // Once primed, accept and produce one beat on every ready cycle.
        send_beat(first, 0);
        for (i = 0; i < 1024; i = i + 1) begin
            active_step(beat_value(i[0], i[1], 8'hff, 1000 + i), 0);
            if (!last_push || !last_pop)
                $fatal(1, "THROUGHPUT_BUBBLE cycle=%0d", cycles);
            throughput_checks = throughput_checks + 1;
        end
        drain;

        for (i = 1; i < 256; i = i + 1) begin
            send_beat(beat_value(1, 1, i[7:0], 3000 + i), 1);
            empty_cycles(3, 1);
            drain;
        end

        // Every stream bit differs between adjacent stored beats. Check the
        // complete 266-bit output on every stalled and accepting cycle.
        first = {2'b11, 8'hff, {256{1'b1}}};
        for (i = 0; i < 266; i = i + 1) begin
            bit_variant = first;
            bit_variant[i] = ~bit_variant[i];
            send_beat(first, 1);
            send_beat(bit_variant, 1);
            empty_cycles(3, 1);
            active_step(266'd0, 0);
            empty_cycles(3, 1);
            drain;
            bit_stall_checks = bit_stall_checks + 1;
        end

        for (i = 0; i < 16; i = i + 1)
            send_packet(i % 4, 5000 + i * 8);
        drain;

        // Link loss suppresses the interface and preserves queued packet tails.
        step(0, 0, third, 0);
        step(0, 0, third, 1);
        step(0, 1, 266'd0, 1);
        send_beat(beat_value(1, 0, 8'hff, 6000), 1);
        step(0, 0, third, 0);
        step(0, 0, third, 1);
        step(0, 1, 266'd0, 1);
        send_beat(beat_value(0, 1, 8'hc0, 6001), 1);
        repeat (7) step(0, 0, third, 0);
        step(0, 1, third, 1);
        drain;
        send_beat(beat_value(1, 0, 8'hff, 6050), 0);
        active_step(266'd0, 0);
        send_beat(beat_value(0, 1, 8'hfc, 6051), 1);
        repeat (9) step(0, 0, third, 0);
        step(0, 1, 266'd0, 1);
        drain;

        // Common reset cancels all queued work, including a partial packet.
        step(1, 1, third, 0);
        step(0, 1, 266'd0, 0);
        send_beat(beat_value(1, 0, 8'hff, 6100), 1);
        step(1, 1, third, 0);
        step(0, 1, 266'd0, 0);
        send_beat(beat_value(1, 0, 8'hff, 6200), 1);
        send_beat(beat_value(0, 1, 8'hf8, 6201), 1);
        step(1, 0, third, 0);
        step(0, 1, 266'd0, 0);
        send_beat(beat_value(1, 0, 8'hff, 6300), 0);
        active_step(266'd0, 0);
        send_beat(beat_value(0, 1, 8'h80, 6301), 1);
        step(1, 1, third, 0);
        step(0, 1, 266'd0, 0);
        drain;

        // The randomized source obeys s_wait by retaining its pending beat.
        // Common reset cancels both the source transaction and the scoreboard.
        for (random_index = 0; random_index < 20000; random_index = random_index + 1) begin
            rng = next_random(rng);
            if (rng[10:0] == 0) begin
                step(1, rng[11], 266'd0, rng[12]);
                pending = 0;
                packet_open = 0;
            end else begin
                if (!pending && rng[2:0] != 0) begin
                    generated_eop = rng[4:3] == 0;
                    pending_beat = beat_value(!packet_open, generated_eop,
                        rng[23:16] == 0 ? 8'h01 : rng[23:16], random_index + 10000);
                    pending = 1;
                end
                step(0, rng[7:5] != 0, pending ? pending_beat : 266'd0,
                    rng[9:8] != 0);
                if (last_push) begin
                    packet_open = !pending_beat[264];
                    pending = 0;
                end
            end
            random_cycles = random_cycles + 1;
        end
        if (pending)
            send_beat(pending_beat, 0);
        drain;

        masks = 0;
        for (i = 1; i < 256; i = i + 1)
            if (mask_seen[i] != 0)
                masks = masks + 1;
        transitions_covered = 0;
        for (i = 0; i < 3; i = i + 1)
            for (j = 0; j < 3; j = j + 1)
                if (transitions[i][j] != 0)
                    transitions_covered = transitions_covered + 1;
        if (masks != 255 || transitions_covered != 7 || bit_stall_checks != 266 ||
            throughput_checks != 1024 || packet_count != 16 ||
            simultaneous == 0 || stalled_cycles == 0 || full_pop_rejections == 0 ||
            reset_empty == 0 || reset_one == 0 || reset_full == 0 ||
            linkdown_full == 0 || link_resumes < 4 ||
            mux_startups < 2 || mux_held_linkdown == 0 || mux_prelink_down == 0 ||
            mux_reset_clears == 0 ||
            storage_reset_cases != 6 || storage_link_cases != 6 ||
            storage_paused_masks != 3072 || storage_invalid_x_checks != 12 ||
            storage_release_checks != 12 ||
            group_boundary_checks != 18 || group_full_checks != 54 ||
            group_stalled_checks != 36 || group_simultaneous_checks != 18 ||
            group_bank_mask[0] != 31 || group_bank_mask[1] != 31 ||
            group_boundary_bank_mask[0] != 511 || group_boundary_bank_mask[1] != 511 ||
            input_beats != output_beats + canceled_beats)
            $fatal(1, "COVERAGE_OR_CONSERVATION_FAILURE");
        $display("PASS taau_pcie_tx_elastic cycles=%0d input_beats=%0d output_beats=%0d canceled_beats=%0d masks=%0d transitions=%0d bit_stalls=%0d throughput=%0d packets=%0d simultaneous=%0d stalled=%0d full_pop_rejections=%0d reset_empty=%0d reset_one=%0d reset_full=%0d linkdown=%0d linkdown_full=%0d link_resumes=%0d mux_startups=%0d mux_held_linkdown=%0d mux_prelink_down=%0d mux_reset_clears=%0d random_cycles=%0d storage_reset_cases=%0d storage_link_cases=%0d storage_paused_masks=%0d storage_invalid_x_checks=%0d storage_release_checks=%0d group_boundary_checks=%0d group_full_checks=%0d group_stalled_checks=%0d group_simultaneous_checks=%0d group_bank0_mask=%0d group_bank1_mask=%0d group_boundary_bank0_mask=%0d group_boundary_bank1_mask=%0d",
            cycles, input_beats, output_beats, canceled_beats, masks,
            transitions_covered, bit_stall_checks, throughput_checks, packet_count,
            simultaneous, stalled_cycles, full_pop_rejections, reset_empty,
            reset_one, reset_full, linkdown_cycles, linkdown_full, link_resumes,
            mux_startups, mux_held_linkdown, mux_prelink_down, mux_reset_clears,
            random_cycles, storage_reset_cases, storage_link_cases, storage_paused_masks,
            storage_invalid_x_checks, storage_release_checks,
            group_boundary_checks, group_full_checks, group_stalled_checks,
            group_simultaneous_checks, group_bank_mask[0], group_bank_mask[1],
            group_boundary_bank_mask[0], group_boundary_bank_mask[1]);
        $fclose(trace);
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "TESTBENCH_TIMEOUT");
    end
endmodule
