`timescale 1ns / 1ps

// Exercise the W slice selected by the production raster core. Substitute
// renderer beats upstream and independent sink backpressure downstream.
module tb_mygpu_renderer_w_slice;
    reg clk = 0, resetn = 0;
    always #1.25 clk = !clk;
    mygpu_raster_core #(.FURY_PROFILE(1),
        .GPU_CLOCK_HZ(400000000), .TMU_CLOCK_HZ(480000000)) dut (
        .s_axi_aclk(clk), .s_axi_aresetn(1'b0),
        .gpu_clk(clk), .gpu_resetn(resetn), .tmu_clk(clk), .tmu_resetn(1'b0)
    );

    reg valid = 0, ready = 0, blocked = 0;
    reg [127:0] data = 0;
    reg [15:0] strb = 0;
    reg last = 0;
    integer cycle = 0, writes = 0, reads = 0;
    integer replacements = 0, held_full = 0, full_resets = 0;
    reg [144:0] queue [0:1];
    reg [15:0] lfsr = 16'hd70a;

    task step(input bit offer, input bit accept, input bit enable_resetn);
        integer used;
        begin
            @(negedge clk);
            resetn = enable_resetn;
            ready = accept;
            // Change all source fields even in idle cycles. A blocked VALID
            // must hold its original tuple until the handshake.
            if (!blocked) begin
                valid = offer;
                data = {~cycle, cycle ^ 32'h98c325ba, cycle, cycle ^ 32'h67891234};
                strb = 16'hf00f ^ (16'h0101 << cycle[2:0]);
                last = cycle % 5 == 0;
            end
            @(posedge clk);
            used = writes - reads;
            if (dut.stream_m_axi_wready !== (used < 2) ||
                dut.stream_m_axi_w_slice_valid !== (used != 0))
                $fatal(1, "W slice handshake cycle=%0d used=%0d", cycle, used);
            if (used != 0 && {dut.stream_buffered_m_axi_wdata,
                dut.stream_buffered_m_axi_wstrb, dut.stream_buffered_m_axi_wlast}
                !== queue[reads % 2])
                $fatal(1, "W slice payload cycle=%0d used=%0d beat=%0d", cycle, used, reads);
            if (!dut.gpu_resetn_local) begin
                if (used == 2) full_resets++;
                reads = writes;
                blocked = 0;
            end else begin
                if (used == 1 && valid && ready) replacements++;
                if (used == 2 && !ready) held_full++;
                if (used != 0 && ready) reads++;
                if (used < 2 && valid) begin
                    queue[writes % 2] = {data, strb, last};
                    writes++;
                end
                blocked = valid && used == 2;
            end
            cycle++;
        end
    endtask

    initial begin
        force dut.stream_m_axi_wvalid = valid;
        force dut.stream_m_axi_wdata = data;
        force dut.stream_m_axi_wstrb = strb;
        force dut.stream_m_axi_wlast = last;
        force dut.stream_m_axi_w_slice_ready = ready;
        repeat (8) @(negedge clk);
        resetn = 1;
        repeat (5) @(negedge clk);

        repeat (16) step(1, 1, 1);  // replace the head every cycle
        repeat (8) step(1, 0, 1);   // hold a full queue and a third offered beat
        repeat (5) step(0, 0, 0);   // clear both entries under backpressure
        repeat (6) step(0, 1, 1);
        repeat (512) begin
            lfsr = {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            step(lfsr[0], lfsr[7], 1);
        end
        repeat (5) step(0, 1, 1);
        if (reads != writes || writes < 100 || replacements < 15 ||
            held_full < 7 || full_resets != 1)
            $fatal(1, "W slice stimulus coverage, writes=%0d reads=%0d", writes, reads);
        $display("PASS renderer W source slice: %0d accepted, %0d replacements, %0d full stalls, reset with two pending",
                 writes, replacements, held_full);
        $finish;
    end
endmodule
