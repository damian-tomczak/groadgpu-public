`timescale 1ns / 1ps

module tb_mygpu_texture_response_queue;
    localparam WIDTH = 161;
    reg clk = 0;
    reg resetn = 0;
    reg flush = 0;
    reg push = 0;
    reg ready = 0;
    reg [WIDTH-1:0] payload = 0;
    reg [WIDTH-1:0] expected [0:3];
    integer count = 0;
    integer head = 0;
    integer seq = 0;
    integer depth, push_i, ready_i, step;
    reg [31:0] rng = 32'h9237b41a;
    always #5 clk = ~clk;

    mygpu_texture_clock_bridge dut (
        .gpu_clk(clk), .gpu_resetn(1'b0),
        .tmu_clk(clk), .tmu_resetn(resetn), .flush(1'b0),
        .descriptor_valid(1'b0), .req_valid(1'b0),
        .mem_read_grant(1'b0), .mem_read_rvalid(1'b0)
    );

    task check_head;
        begin
            if (dut.response_stage_valid !== (count != 0) ||
                (count != 0 && dut.response_egress_stage.s_data !== expected[head])) begin
                $display("FAIL TMU response queue at cycle %0d depth %0d: expected %h got %h valid %b",
                         seq, count, expected[head], dut.response_egress_stage.s_data,
                         dut.response_stage_valid);
                $finish;
            end
        end
    endtask

    task tick;
        input send, accept, reset_active, flush_active;
        begin
            @(negedge clk);
            resetn = !reset_active;
            flush = flush_active;
            push = send;
            ready = accept;
            rng = {rng[30:0], rng[31] ^ rng[21] ^ rng[1] ^ rng[0]};
            seq = seq + 1;
            payload = {rng[0], seq[31:0], rng, ~rng, seq[31:0] ^ rng, ~seq[31:0]};
            #1;
            check_head;
            @(posedge clk);
            if (reset_active || flush_active) begin
                head = 0;
                count = 0;
            end else begin
                if (accept && count != 0) begin
                    head = (head + 1) % 4;
                    count = count - 1;
                end
                if (send) begin
                    if (count == 4) begin
                        $display("FAIL test attempted to exceed four credits");
                        $finish;
                    end
                    expected[(head + count) % 4] = payload;
                    count = count + 1;
                end
            end
            #1;
            check_head;
        end
    endtask

    initial begin
        // Only drive the local queue boundary. Compare its visible head to an
        // independent FIFO on every clock, including clocks with no transfer.
        force dut.cache_response_pipe_valid = push;
        force dut.cache_response_pipe_data = payload;
        force dut.response_egress_input_ready_replica = ready;
        force dut.tmu_flush = flush;
        for (depth = 0; depth <= 4; depth = depth + 1) begin
            for (push_i = 0; push_i <= 1; push_i = push_i + 1) begin
                for (ready_i = 0; ready_i <= 1; ready_i = ready_i + 1) begin
                    if (depth != 4 || !push_i || ready_i) begin
                        repeat (depth) tick(1, 0, 0, 0);
                        tick(push_i[0], ready_i[0], 0, 0);
                        while (count != 0) tick(0, 1, 0, 0);
                    end
                end
            end
            repeat (depth) tick(1, 0, 0, 0);
            tick(1, 1, 0, 1);
            repeat (depth) tick(1, 0, 0, 0);
            tick(1, 1, 1, 0);
        end
        // Replace the head at full occupancy on consecutive clocks; then
        // vary backpressure independently of the changing input payload.
        repeat (4) tick(1, 0, 0, 0);
        repeat (64) tick(1, 1, 0, 0);
        repeat (64) tick(0, 0, 0, 0);
        for (step = 0; step < 4096; step = step + 1)
            tick(rng[12] && (count < 4 || rng[5]), rng[5], 0, 0);
        while (count != 0) tick(0, 1, 0, 0);
        $display("PASS four-slot TMU response queue, %0d clocks", seq);
        $finish;
    end
endmodule
