`timescale 1ns/1ps

// This peer models ordered, unbackpressurable APP returns. It does not model
// the Gowin controller/PHY or establish its numeric outstanding-read capacity.
module tb_read_pipeline;
    parameter integer DEPTH = 2;
    parameter integer TEST_TIMEOUT = 100;
    integer mode = 1;
    reg clk = 0;
    always #5 clk = ~clk;

    reg rst = 1, init_calib_complete = 1;
    reg desc_valid = 0, desc_write = 0, desc_range_error = 0;
    wire desc_ready;
    reg [31:0] desc_addr = 32'h1000, desc_bytes = 1024;
    reg [15:0] desc_tag = 16'h5a;
    reg s_valid = 0, s_last = 0;
    wire s_ready;
    reg [255:0] s_data = 0;
    reg [31:0] s_keep = 32'hffffffff;
    wire m_valid, m_last;
    reg m_ready = 1;
    wire [255:0] m_data;
    wire [31:0] m_keep;
    wire status_valid, fault, busy;
    reg status_ready = 0;
    wire [3:0] status_code;
    wire [15:0] status_tag;
    wire [31:0] status_bytes;
    wire [28:0] app_addr;
    wire [2:0] app_cmd;
    wire app_en, app_burst, app_wdf_wren, app_wdf_end;
    reg app_rdy = 1, app_wdf_rdy = 1;
    wire [255:0] app_wdf_data;
    wire [31:0] app_wdf_mask;
    wire [255:0] app_rd_data;
    wire app_rd_data_valid, app_rd_data_end;
    reg delayed_valid = 0, inject = 0;
    reg delayed_end = 1;
    reg [255:0] delayed_data = 0;

    frame_dma_ddr #(
        .MEMORY_BYTES(33'd16777216),
        .TIMEOUT_CYCLES(TEST_TIMEOUT),
        .READ_FIFO_DEPTH(DEPTH)
    ) dut (.*);

    integer cycle = 0, checks = 0, reads = 0, writes = 0, data_writes = 0;
    integer observed = 0, max_pending = 0;
    integer pending = 0, head = 0, tail = 0, start_cycle = 0, finish_cycle = 0;
    reg [31:0] addresses [0:255];
    integer due [0:255];
    reg [31:0] expected_read_base = 0, expected_read_bytes = 0;
    reg command_stalled = 0, read_stalled = 0;
    reg [31:0] held_command;
    reg [288:0] held_read;
    wire immediate = mode == 0 || mode == 16;

    assign app_rd_data_valid = inject || (immediate ?
        (app_en && app_rdy && app_cmd == 1) : delayed_valid);
    assign app_rd_data = inject ? 256'h55 :
        immediate ? row(app_addr * 4) : delayed_data;
    assign app_rd_data_end = mode != 6 && delayed_end;

    function automatic [255:0] row(input [31:0] address);
        integer byte_index;
        begin
            for (byte_index = 0; byte_index < 32; byte_index = byte_index + 1)
                row[byte_index * 8 +: 8] = (address + byte_index) ^
                    ((address + byte_index) >> 8) ^ 8'h53;
        end
    endfunction

    always @(posedge clk) begin
        cycle = cycle + 1;
        if (rst) begin
            pending = 0;
            head = 0;
            tail = 0;
            observed = 0;
            reads = 0;
            writes = 0;
            data_writes = 0;
            max_pending = 0;
        end else begin
            if (desc_valid && desc_ready && !desc_write) begin
                expected_read_base = desc_addr;
                expected_read_bytes = desc_bytes;
            end
            if (!fault && command_stalled &&
                (!app_en || {app_cmd, app_addr} !== held_command))
                $fatal(1, "APP command changed under stall");
            if (!fault && read_stalled &&
                (!m_valid || {m_last, m_keep, m_data} !== held_read))
                $fatal(1, "read output changed under stall");

            if (!immediate && delayed_valid) begin
                pending = pending - 1;
                head = (head + 1) % 256;
            end
            if (app_en && app_rdy) begin
                if (app_cmd == 1) begin
                    if (app_addr * 4 != expected_read_base + reads * 32)
                        $fatal(1, "read issue ordering");
                    reads = reads + 1;
                    if (!immediate) begin
                        addresses[tail] = app_addr * 4;
                        due[tail] = cycle + (mode == 2 ? 4 : 20);
                        tail = (tail + 1) % 256;
                        pending = pending + 1;
                    end
                    if (pending > max_pending) max_pending = pending;
                    if (pending > DEPTH) $fatal(1, "unreserved APP command");
                end else begin
                    if (app_cmd != 0 || app_addr * 4 != 32'h8000 + writes * 32)
                        $fatal(1, "write command/address changed");
                    writes = writes + 1;
                end
            end
            if (app_wdf_wren && app_wdf_rdy) begin
                if (!app_wdf_end ||
                    app_wdf_data !== row(32'h8000 + data_writes * 32) ||
                    app_wdf_mask != 0)
                    $fatal(1, "write path changed");
                data_writes = data_writes + 1;
            end
            if (m_valid && m_ready) begin
                // Compare every byte lane, including the physical partial-tail
                // row. m_keep separately limits the descriptor's valid bytes.
                if (m_data !== row(expected_read_base + observed))
                    $fatal(1, "read data ordering at byte %0d", observed);
                if (m_last !== (expected_read_bytes - observed <= 32) ||
                    m_keep !== (32'hffffffff >>
                    (32 - (expected_read_bytes - observed >= 32 ?
                    32 : expected_read_bytes - observed))))
                    $fatal(1, "read final mask");
                observed = observed + (expected_read_bytes - observed >= 32 ?
                    32 : expected_read_bytes - observed);
                checks = checks + 1;
            end
        end
        command_stalled = !rst && !fault && app_en && !app_rdy;
        held_command = {app_cmd, app_addr};
        read_stalled = !rst && !fault && m_valid && !m_ready;
        held_read = {m_last, m_keep, m_data};
    end

    always @(negedge clk) begin
        delayed_valid = 0;
        delayed_end = 1;
        if (!rst && !immediate && pending > 0 &&
            due[head] <= cycle && mode != 8) begin
            delayed_valid = 1;
            delayed_data = row(addresses[head]);
            if (mode == 14 && head == 1) delayed_end = 0;
        end
        app_rdy = mode == 4 ? cycle % 7 == 0 : 1;
        app_wdf_rdy = cycle % 5 != 0;
        if (mode == 3) m_ready = cycle % 80 >= 35;
        // Hold the first good beat until the next malformed APP return. The
        // output acceptance and response error then occur on the same edge.
        if (mode == 14) m_ready = delayed_valid && head == 1;
    end

    task automatic ticks(input integer count);
        repeat (count) @(negedge clk);
    endtask

    task automatic descriptor;
        begin
            desc_valid = 1;
            do @(posedge clk); while (!desc_ready);
            @(negedge clk);
            desc_valid = 0;
        end
    endtask

    task automatic finish(input integer error_code);
        reg [51:0] saved;
        begin
            while (!status_valid) ticks(1);
            if (status_code != error_code || status_tag != desc_tag ||
                (error_code == 0 && status_bytes != desc_bytes) ||
                (error_code != 0 && status_bytes != observed))
                $fatal(1, "completion mismatch code=%d bytes=%d",
                    status_code, status_bytes);
            saved = {status_code, status_tag, status_bytes};
            ticks(5);
            if (!status_valid || saved !==
                {status_code, status_tag, status_bytes} || desc_ready)
                $fatal(1, "status not held");
            status_ready = 1;
            ticks(1);
            status_ready = 0;
            checks = checks + 1;
        end
    endtask

    integer index;
    initial begin
        if ($value$plusargs("mode=%d", mode)) begin end
        ticks(5);
        rst = 0;
        ticks(4);
        if (mode == 7) begin
            inject = 1;
            ticks(1);
            inject = 0;
            ticks(2);
            if (!fault || !status_valid || desc_ready)
                $fatal(1, "orphan response not quarantined");
        end else if (mode == 12) begin
            desc_addr = 32'hffffffe0;
            descriptor();
            finish(2);
            if (reads || writes) $fatal(1, "range error issued APP");
        end else begin
            if (mode == 11) desc_bytes = 45;
            if (mode == 13) desc_bytes = 3686400;
            if (mode == 15) begin
                desc_bytes = 32;
                m_ready = 0;
            end
            start_cycle = cycle;
            descriptor();
            if (mode == 9) begin
                ticks(5);
                init_calib_complete = 0;
                ticks(5);
                if (!fault || !status_valid || app_en)
                    $fatal(1, "calibration loss not quarantined");
                ticks(30);
                if (pending || app_en || desc_ready)
                    $fatal(1, "accepted APP reads did not drain after fault");
                // Internal observation is limited to proving retained late
                // responses are captured despite the sticky external fault.
                if (reads == 0 || reads != max_pending || dut.read_inflight != 0 ||
                    dut.read_queued != reads || m_valid || !busy)
                    $fatal(1, "late response storage was not retained");
                for (index = 0; index < reads; index = index + 1)
                    if (dut.read_fifo[index] !==
                        row(expected_read_base + index * 32))
                        $fatal(1, "late response contents were not retained");
            end else if (mode == 10) begin
                ticks(5);
                // The response model is reset together with the bridge.
                rst = 1;
                ticks(3);
                rst = 0;
                ticks(3);
                if (fault || busy || status_valid || app_en)
                    $fatal(1, "shared reset failed");
            end else if (mode == 15) begin
                while (!m_valid) ticks(1);
                if (pending != 0 || dut.read_inflight != 0)
                    $fatal(1, "orphan test still has an outstanding APP read");
                inject = 1;
                m_ready = 1;
                ticks(1);
                inject = 0;
                finish(7);
                if (observed != 32 || !fault || desc_ready || app_en)
                    $fatal(1, "orphan plus final pop did not retain accepted prefix");
            end else if (mode == 6 || mode == 8 || mode == 14) begin
                finish(mode == 8 ? 5 : 7);
                if (mode == 14 && observed != 32)
                    $fatal(1, "bad END plus pop did not accept exactly one good beat");
                if (!fault || desc_ready || app_en)
                    $fatal(1, "bad/missing response not quarantined");
            end else begin
                if (mode == 5) begin
                    // A pending write cannot change the admitted read owner.
                    desc_write = 1;
                    desc_valid = 1;
                    desc_addr = 32'h8000;
                    ticks(3);
                    if (desc_ready) $fatal(1, "write admitted during read");
                    desc_valid = 0;
                    desc_write = 0;
                    desc_addr = 32'h1000;
                end
                finish(0);
                finish_cycle = cycle;
                if (observed != desc_bytes ||
                    reads != (desc_bytes + 31) / 32 || writes || fault)
                    $fatal(1, "incomplete read");
                if (!immediate && DEPTH > 1 && mode != 11 &&
                    max_pending != DEPTH)
                    $fatal(1, "outstanding read credit not exercised");
                if (mode == 5) begin
                    desc_write = 1;
                    desc_addr = 32'h8000;
                    desc_bytes = 64;
                    desc_tag = 16'h5b;
                    descriptor();
                    for (index = 0; index < 2; index = index + 1) begin
                        s_valid = 1;
                        s_data = row(32'h8000 + index * 32);
                        s_last = index == 1;
                        do @(posedge clk); while (!s_ready);
                        @(negedge clk);
                        s_valid = 0;
                    end
                    finish(0);
                    if (writes != 2 || data_writes != 2 || fault)
                        $fatal(1, "write path count mismatch");
                end
            end
        end
        $display("MEMORY_READ_PIPELINE_PASS mode=%0d depth=%0d checks=%0d reads=%0d max_pending=%0d bytes=%0d read_cycles=%0d",
            mode, DEPTH, checks, reads, max_pending, observed,
            finish_cycle - start_cycle);
        $finish;
    end

    initial begin
        #200000000;
        $fatal(1, "read pipeline watchdog");
    end
endmodule
