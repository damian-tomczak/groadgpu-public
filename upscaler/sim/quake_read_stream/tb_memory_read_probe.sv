`timescale 1ns/1ps
// Memory-only diagnostic admission and mailbox RAM adapters with a typed
//256-bit DDR peer. DIAG_LEASE owns the test allocation, and the fixture engine
// must remain idle. No image is rendered or upscaled in this test.
module tb_memory_read_probe #(parameter integer LOW_MEMORY = 0);
    localparam [31:0] BASE = 32'h04000000, DATA_BASE = BASE + 64;
    localparam integer DATA_BYTES = 3686400;
    localparam [31:0] DATA_END = DATA_BASE + DATA_BYTES, WINDOW_END = DATA_END + 64;
    localparam integer MEMORY_BYTES = LOW_MEMORY ? WINDOW_END - 32 : 1073741824;
    localparam integer MEMORY_WORDS = (DATA_BYTES + 128) / 32;
    localparam integer OPEN_CAPABILITY = 7;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1, transport_reset = 0, command_valid = 0, done_ready = 0, memory_fault = 0;
    reg [15:0] opcode = 0;
    reg [13:0] command_bytes = 0;
    reg [31:0] command_address = 0, argument = 0;
    wire command_ready, done_valid, reply_we, failed, backend_idle;
    wire [9:0] payload_address, reply_address;
    wire [31:0] payload_data, reply_data, done_error, done_argument;
    wire [13:0] done_bytes;
    reg [255:0] payload [0:93], reply [0:93];
    reg [255:0] payload_row = 0;
    wire [7:0] payload_row_address, reply_row_address;
    wire reply_row_we, payload_fault;
    wire [255:0] reply_row_data;
    wire word_request;

    wire descriptor_valid, descriptor_ready, descriptor_write;
    wire [31:0] descriptor_address, descriptor_bytes;
    wire [15:0] descriptor_tag;
    wire write_valid, write_ready, write_last;
    wire [255:0] write_data;
    wire [31:0] write_keep;
    wire read_valid, read_ready, read_last;
    wire [255:0] read_data;
    wire [31:0] read_keep;
    wire status_valid, status_ready;
    wire [3:0] status_code;
    wire [15:0] status_tag;
    wire [31:0] status_bytes;

    reg [255:0] memory [0:MEMORY_WORDS-1];
    reg [255:0] expected [0:MEMORY_WORDS-1];
    reg active = 0, active_write = 0, release_stream = 0;
    reg [31:0] active_address = 0, active_bytes = 0;
    reg [15:0] active_tag = 0;
    integer beat = 0, beat_count = 0, status_delay = 0;
    integer mode = 0, cycles = 0, checks = 0, descriptors = 0;
    integer read_descriptors = 0, write_descriptors = 0, writes = 0, reads = 0;
    integer complete_allocations = 0, input_commands = 0, output_commands = 0;
    reg descriptor_stalled = 0, write_stalled = 0;
    reg [80:0] held_descriptor;
    reg [288:0] held_write;
    reg [31:0] output_base = 0, output_end = 0;

    wire hold_descriptor = (mode == 1 && !release_stream) || mode == 10;
    wire hold_stream = mode == 3 && !release_stream;
    assign descriptor_ready = !active && cycles % 4 != 0 && !hold_descriptor;
    assign write_ready = active && active_write && beat < beat_count &&
                         cycles % 3 != 0 && !hold_stream;
    assign read_valid = active && !active_write && beat < beat_count &&
                        cycles % 5 != 0 && !hold_stream;
    assign read_data = memory[((active_address - BASE) >> 5) + beat];
    assign read_keep = mode == 7 && beat == 0 ? 32'hfffffffe : 32'hffffffff;
    assign read_last = mode == 8 && beat == 0 ? 1'b1 : beat + 1 == beat_count;
    assign status_valid = active && beat == beat_count && status_delay == 0 && mode != 11;
    assign status_code = mode == 4 ? 4'd6 : 4'd0;
    assign status_tag = mode == 5 ? active_tag + 1'b1 : active_tag;
    assign status_bytes = mode == 6 ? active_bytes - 32 : active_bytes;

    taau_read_batch_frame_service #(
        .MEMORY_BYTES(MEMORY_BYTES), .TIMEOUT_CYCLES(5000),
        .ENGINE_BURST_ENABLE(1), .DIRECT_OUTPUT_ENABLE(1), .HOST_BURST_ENABLE(1),
        .READ_RANGE_ENABLE(1), .MEMORY_PROBE_ENABLE(1)
    ) dut (
        .clk(clk), .rst(rst), .transport_reset(transport_reset), .reply_commit(1'b0),
        .memory_ready(1'b1), .memory_fault(memory_fault), .memory_busy(active),
        .cmd_valid(command_valid), .cmd_ready(command_ready), .cmd_opcode(opcode),
        .cmd_payload_bytes(command_bytes), .cmd_ddr_offset(command_address),
        .cmd_flags(32'd0), .cmd_arg0(argument), .cmd_arg1(32'd0), .cmd_arg2(32'd0), .cmd_arg3(32'd0),
        .payload_read_addr(payload_address), .payload_read_data(payload_data),
        .reply_we(reply_we), .reply_addr(reply_address), .reply_wdata(reply_data),
        .done_valid(done_valid), .done_ready(done_ready), .done_error(done_error),
        .done_payload_bytes(done_bytes), .done_arg0(done_argument), .done_arg1(), .done_arg2(), .done_arg3(),
        .mem_req_valid(word_request), .mem_req_ready(1'b0), .mem_req_write(),
        .mem_req_addr(), .mem_req_wdata(), .mem_req_wstrb(),
        .mem_rsp_valid(1'b0), .mem_rsp_ready(), .mem_rsp_rdata(64'd0), .mem_rsp_error(1'b0),
        .burst_desc_valid(descriptor_valid), .burst_desc_ready(descriptor_ready),
        .burst_desc_write(descriptor_write), .burst_desc_addr(descriptor_address),
        .burst_desc_bytes(descriptor_bytes), .burst_desc_tag(descriptor_tag),
        .burst_s_valid(write_valid), .burst_s_ready(write_ready), .burst_s_data(write_data),
        .burst_s_keep(write_keep), .burst_s_last(write_last),
        .burst_m_valid(read_valid), .burst_m_ready(read_ready), .burst_m_data(read_data),
        .burst_m_keep(read_keep), .burst_m_last(read_last),
        .burst_status_valid(status_valid), .burst_status_ready(status_ready),
        .burst_status_code(status_code), .burst_status_tag(status_tag), .burst_status_bytes(status_bytes),
        .backend_idle(backend_idle), .failed(failed)
    );
    taau_read_batch_payload_adapter payload_adapter (
        .clk(clk), .rst(rst), .transport_reset(transport_reset),
        .command_start(command_valid && command_ready),
        .word_read_addr(payload_address), .word_read_data(payload_data),
        .row_read_addr(payload_row_address), .row_read_data(payload_row),
        .word_write_enable(reply_we), .word_write_addr(reply_address), .word_write_data(reply_data),
        .backend_done_valid(done_valid), .row_write_enable(reply_row_we),
        .row_write_addr(reply_row_address), .row_write_data(reply_row_data), .fault(payload_fault)
    );

    task automatic check(input bit good, input string reason);
        checks = checks + 1;
        if (!good) $fatal(1, "%s mode=%0d cycle=%0d state=%0d", reason, mode, cycles, dut.state);
    endtask

    always @(posedge clk) begin
        cycles <= cycles + 1;
        payload_row <= payload[payload_row_address];
        if (reply_row_we) reply[reply_row_address] <= reply_row_data;
        if (rst) begin
            active <= 0;
            release_stream <= 0;
            descriptor_stalled <= 0;
            write_stalled <= 0;
        end else begin
            if (transport_reset) release_stream <= 1;
            check(!word_request, "host burst mode never emits an 8-byte memory request");
            check(!dut.frame_submit && !dut.history_job_valid && !dut.frame_port &&
                  !dut.engine_busy && !dut.history_busy, "diagnostic service never admits engine/history jobs");
            if (descriptor_stalled && !transport_reset && !failed && !dut.h_fault)
                check(descriptor_valid && {descriptor_write, descriptor_address, descriptor_bytes, descriptor_tag} === held_descriptor,
                      "stalled descriptor stays immutable");
            descriptor_stalled <= descriptor_valid && !descriptor_ready;
            held_descriptor <= {descriptor_write, descriptor_address, descriptor_bytes, descriptor_tag};
            if (write_stalled && !failed && !dut.h_fault)
                check(write_valid && {write_data, write_keep, write_last} === held_write,
                      "stalled write beat stays immutable");
            write_stalled <= write_valid && !write_ready;
            held_write <= {write_data, write_keep, write_last};
            if (active && !failed)
                check(!backend_idle && !command_ready && !dut.soft_reset,
                      "accepted transaction retains backend ownership");
            if (descriptor_valid && descriptor_ready) begin
                check(!active, "one active host descriptor");
                check(descriptor_address[4:0] == 0 && descriptor_bytes >= 32 &&
                      descriptor_bytes <= 3008 && descriptor_bytes[4:0] == 0 && descriptor_address >= BASE &&
                      {1'b0, descriptor_address} + descriptor_bytes <= WINDOW_END,
                      "exact aligned descriptor span admitted");
                active <= 1;
                active_write <= descriptor_write;
                active_address <= descriptor_address;
                active_bytes <= descriptor_bytes;
                active_tag <= descriptor_tag;
                beat <= 0;
                beat_count <= descriptor_bytes / 32;
                status_delay <= 7;
                descriptors <= descriptors + 1;
                if (descriptor_write) write_descriptors <= write_descriptors + 1;
                else read_descriptors <= read_descriptors + 1;
            end
            if (write_valid && write_ready) begin
                check(write_keep == 32'hffffffff && write_last == (beat + 1 == beat_count),
                      "write keep and last cover the exact admitted span");
                memory[((active_address - BASE) >> 5) + beat] <= write_data;
                beat <= beat + 1;
                writes <= writes + 1;
            end
            if (read_valid && read_ready) begin
                beat <= beat + 1;
                reads <= reads + 1;
            end
            if (active && beat == beat_count && status_delay > 0)
                status_delay <= status_delay - 1;
            if (status_valid && status_ready) active <= 0;
        end
    end

    task automatic clear_packet;
        for (integer index = 0; index < 94; index = index + 1) begin
            payload[index] = 0;
            reply[index] = 0;
        end
    endtask
    task automatic put(input integer index, input [31:0] value);
        payload[index / 8][32 * (index % 8) +: 32] = value;
    endtask
    task automatic start(input [15:0] operation, input [13:0] count,
                         input [31:0] address, input [31:0] argument_value);
        @(negedge clk);
        opcode = operation; command_bytes = count; command_address = address;
        argument = argument_value; command_valid = 1;
        while (!command_ready) @(negedge clk);
        @(posedge clk); @(negedge clk); command_valid = 0;
    endtask
    task automatic finish(input [31:0] error, input [13:0] count, input [31:0] argument_value);
        reg [77:0] held;
        while (!done_valid) @(negedge clk);
        held = {done_error, done_bytes, done_argument};
        repeat (3) begin
            @(negedge clk);
            check(done_valid && {done_error, done_bytes, done_argument} === held,
                  "completion remains immutable under backpressure");
        end
        check(done_error == error && done_bytes == count && done_argument == argument_value,
              "validated command completion shape");
        check(!payload_fault, "mailbox RAM packing remains consistent");
        done_ready = 1;
        @(posedge clk); @(negedge clk); done_ready = 0;
    endtask
    task automatic config_payload;
        clear_packet(); put(0, 1);
        put(2, 32'h100000); put(3, 2560); put(4, 32'h100000);
        put(5, 32'h200000); put(6, 2560); put(7, 32'h100000);
        put(8, 32'h400000); put(9, 10240); put(10, 32'h800000);
        put(11, 32'hc00000); put(12, 10240); put(13, 32'h800000);
        put(14, 32'h1400000); put(15, 5120); put(16, 32'h400000);
        put(17, 32'h1800000); put(18, 5120); put(19, 32'h400000);
    endtask
    task automatic configure;
        config_payload();
        start(5, 80, 0, 0); finish(0, 0, 0);
    endtask
    function automatic [255:0] pattern(input [31:0] address);
        reg [255:0] value;
        for (integer lane = 0; lane < 8; lane = lane + 1)
            value[lane * 32 +: 32] = (address + lane * 4) ^ 32'ha57b3c91;
        return value;
    endfunction
    task automatic prepare_upload(input [31:0] address, input integer count);
        clear_packet();
        for (integer index = 0; index < count / 32; index = index + 1) begin
            payload[index] = pattern(address + index * 32) ^ {8{32'h1937acf0}};
            expected[((address - BASE) >> 5) + index] = payload[index];
        end
    endtask
    task automatic compare_reply(input [31:0] address, input integer count);
        for (integer index = 0; index < count / 32; index = index + 1)
            check(reply[index] === expected[((address - BASE) >> 5) + index],
                  $sformatf("all readback bytes match at %08x", address + BASE + index * 32));
    endtask
    task automatic compare_memory;
        for (integer index = 0; index < MEMORY_WORDS; index = index + 1)
            check(memory[index] === expected[index],
                  $sformatf("entire memory and guards match at %08x", BASE + index * 32));
    endtask

    task automatic lease(input [63:0] id, input [31:0] expected_sequence, input [31:0] error);
        clear_packet(); put(0, 1); put(1, id[31:0]); put(2, id[63:32]);
        start(11, 16, 0, 0); finish(error, 0, expected_sequence);
    endtask
    task automatic release_lease(input [63:0] id, input [31:0] sequence_value, input [31:0] error);
        clear_packet(); put(0, 1); put(1, sequence_value); put(2, id[31:0]); put(3, id[63:32]);
        start(7, 16, 0, 0); finish(error, 0, 0);
    endtask
    task automatic no_memory_command(input [15:0] operation, input [13:0] count,
                                      input [31:0] address, input [31:0] value, input [31:0] error);
        integer before_count;
        before_count = descriptors;
        start(operation, count, address, value); finish(error, 0, 0);
        check(descriptors == before_count, "rejection or admission-only command does not touch DDR");
    endtask
    task automatic normal_tests;
        integer before_count, count, ranges;
        check(!dut.owned && !dut.diag_lease && dut.diag_last_lease_id == 0,
              "OPEN starts an empty diagnostic epoch");
        no_memory_command(6, 112, 0, 0, 1);
        no_memory_command(8, 0, 0, 0, 1);
        lease(0, 0, 1);
        clear_packet(); put(0, 1); put(1, 1); put(3, 1);
        no_memory_command(11, 16, 0, 0, 1);
        clear_packet(); put(0, 1); put(1, 1);
        no_memory_command(11, 12, 0, 0, 1);
        no_memory_command(11, 16, 32, 0, 1);
        no_memory_command(11, 16, 0, 32, 1);
        no_memory_command(3, 32, BASE - 32, 0, 1);
        no_memory_command(3, 64, WINDOW_END - 32, 0, 1);
        no_memory_command(4, 0, BASE - 32, 32, 1);
        no_memory_command(4, 0, WINDOW_END - 32, 64, 1);
        no_memory_command(4, 0, 32'hffffffe0, 64, 1);
        no_memory_command(9, 0, DATA_BASE, 32, 1);
        no_memory_command(10, 0, DATA_BASE, 32, 1);
        // Seed both guards and the entire fixed-HD allocation using true bursts.
        for (integer position = 0; position < DATA_BYTES + 128; position = position + count) begin
            count = DATA_BYTES + 128 - position;
            if (count > 3008) count = 3008;
            prepare_upload(BASE + position, count);
            start(3, count, BASE + position, 0); finish(0, 0, count);
            input_commands = input_commands + 1;
        end
        clear_packet(); start(4, 0, BASE, 64); finish(0, 64, 0); compare_reply(BASE, 64);
        lease(64'h100000001, 1, 0);
        check(dut.owned && dut.diag_lease && dut.owned_id == 64'h100000001 &&
              dut.owned_output_base == DATA_BASE && dut.owned_output_end == DATA_END,
              "DIAG_LEASE owns only the exact data extent with full 64-bit identity");
        lease(64'h100000002, 0, 1);
        no_memory_command(3, 32, DATA_BASE, 0, 1);
        no_memory_command(3, 32, BASE, 0, 1);
        no_memory_command(9, 0, BASE, 32, 1);
        no_memory_command(9, 0, DATA_END - 32, 64, 1);
        no_memory_command(10, 0, DATA_BASE, 63200, 1);
        no_memory_command(10, 0, DATA_END - 32, 64, 1);
        no_memory_command(10, 0, 32'hffffffe0, 64, 1);
        no_memory_command(2, 0, 0, 0, 2);
        // READ_RANGE admission itself performs no DDR. The packet frontend's
        // 3008B RAW children are reproduced here, across the complete image.
        ranges = 0;
        for (integer range_position = 0; range_position < DATA_BYTES; range_position = range_position + count) begin
            count = DATA_BYTES - range_position;
            if (count > 63168) count = 63168;
            before_count = descriptors;
            start(10, 0, DATA_BASE + range_position, count); finish(0, 0, count);
            check(descriptors == before_count, "READ_RANGE validates full extent without DDR");
            ranges = ranges + 1;
            for (integer position = 0; position < count; position = position + 3008) begin
                integer chunk;
                chunk = count - position;
                if (chunk > 3008) chunk = 3008;
                clear_packet(); start(9, 0, DATA_BASE + range_position + position, chunk); finish(0, chunk, 0);
                compare_reply(DATA_BASE + range_position + position, chunk);
                output_commands = output_commands + 1;
            end
        end
        check(ranges == 59 && output_commands == 1226, "full fixed-HD data expands to 59 ranges and 1226 DDR bursts");
        compare_memory(); complete_allocations = 1;
        release_lease(64'h100000001, 2, 1);
        release_lease(1, 1, 1);
        release_lease(64'h100000001, 1, 0);
        check(!dut.owned && !dut.diag_lease && dut.diag_last_lease_id == 64'h100000001,
              "RELEASE clears ownership without losing monotonic lease epoch");
        lease(64'h100000001, 0, 1);
        lease(1, 0, 1);
        lease(64'h100000002, 2, 0);
        release_lease(64'h100000002, 2, 0);
        force dut.frame_sequence = 32'hffffffff;
        lease(64'h100000003, 0, 1);
        release dut.frame_sequence;
        start(2, 0, 0, 0); finish(0, 0, 0);
        check(!dut.session && !dut.diag_lease && dut.diag_last_lease_id == 0 && dut.frame_sequence == 0,
              "CLOSE clears diagnostic epoch");
        start(1, 0, 0, 0); finish(0, 0, 7); configure(); lease(1, 1, 0);
        release_lease(1, 1, 0);
    endtask
    task automatic cancel_tests;
        integer before_count;
        lease(1, 1, 0);
        clear_packet(); start(9, 0, DATA_BASE, 3008);
        if (mode == 1) begin
            while (descriptor_valid !== 1'b1) @(negedge clk);
        end else begin
            while (active !== 1'b1 || (mode == 2 && beat < 2)) @(negedge clk);
        end
        before_count = descriptors;
        transport_reset = 1;
        repeat (3) @(negedge clk);
        check(!command_ready && !done_valid, "cancel suppresses unpublished completion and command admission");
        transport_reset = 0;
        while (!backend_idle) @(negedge clk);
        check(!failed && !active && !dut.owned && !dut.diag_lease && dut.diag_last_lease_id == 0 && !dut.session,
              "cancel drains accepted or reserved burst then clears lease epoch");
        check(descriptors == before_count || descriptors == before_count + 1, "cancel does not duplicate a reserved transaction");
        check(descriptors == 1 && read_descriptors == 1 && reads == 94, "cancel drains exactly the one reserved 3008-byte read");
        start(1, 0, 0, 0); finish(0, 0, 7); configure(); lease(1, 1, 0); release_lease(1, 1, 0);
    endtask
    initial begin
        if (!$value$plusargs("mode=%d", mode)) mode = 0;
        for (integer index = 0; index < MEMORY_WORDS; index = index + 1) begin
            memory[index] = pattern(BASE + index * 32);
            expected[index] = memory[index];
        end
        clear_packet(); repeat (5) @(negedge clk); rst = 0;
        // Before CONFIG no diagnostic ownership or range may be granted.
        start(1, 0, 0, 0); finish(0, 0, 7);
        lease(1, 0, 1);
        configure();
        if (LOW_MEMORY) begin
            lease(1, 0, 1);
            no_memory_command(3, 32, BASE, 0, 1);
            no_memory_command(4, 0, BASE, 32, 1);
            check(descriptors == 0, "an incomplete diagnostic window cannot be used");
        end else if (mode == 0) normal_tests();
        else if (mode == 1 || mode == 2 || mode == 3) cancel_tests();
        else if (mode == 4 || mode == 10 || mode == 11) begin
            prepare_upload(DATA_BASE, 32); start(3, 32, DATA_BASE, 0); finish(mode == 4 ? 3 : 4, 0, 0);
            check(failed, "memory status error retains terminal sticky fault");
            repeat (5) @(negedge clk); check(!command_ready, "failed epoch cannot accept another command");
        end else if (mode == 5) begin
            lease(1, 1, 0);
            rst = 1; repeat (3) @(negedge clk); rst = 0;
            check(!dut.owned && !dut.diag_lease && dut.diag_last_lease_id == 0, "common reset clears diagnostic lease epoch");
            start(1, 0, 0, 0); finish(0, 0, 7);
        end
        // Configuration that overlaps the allocation is rejected, before DDR.
        if (!failed) begin
            rst = 1; repeat (3) @(negedge clk); rst = 0;
            start(1, 0, 0, 0); finish(0, 0, 7);
            config_payload(); put(2, BASE);
            no_memory_command(5, 80, 0, 0, 1);
        end
        $display("PASS memory_read_probe mode=%0d low_memory=%0d checks=%0d descriptors=%0d reads=%0d writes=%0d input_commands=%0d output_commands=%0d complete_allocations=%0d", mode, LOW_MEMORY, checks, descriptors, reads, writes, input_commands, output_commands, complete_allocations);
        $finish;
    end
    initial begin repeat (12000000) @(posedge clk); $fatal(1, "global watchdog"); end
endmodule
module tb_memory_read_probe_low_memory;
    tb_memory_read_probe #(.LOW_MEMORY(1)) test();
endmodule
