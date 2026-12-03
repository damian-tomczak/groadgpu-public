`timescale 1ns / 1ps

// A full native clear has more bursts than the response counter can hold.
// Delay B responses until capacity is reached, then drain with AW/W stalls.
module tb_mygpu_framebuffer_clear_capacity;
    reg clk = 0, resetn = 0, start = 0;
    always #4 clk = ~clk;
    localparam [63:0] BASE = 64'h0000_0000_8f80_0000;
    reg [15:0] width = 1600, height = 912;
    reg [31:0] stride = 6400;
    reg [63:0] target = BASE;
    reg inject_error = 0;
    wire done, busy, error;
    wire [63:0] awaddr;
    wire [7:0] awlen;
    wire awvalid, awready, wvalid, wready, wlast, bready;
    wire [127:0] wdata;
    wire [15:0] wstrb;
    reg bvalid = 0;
    reg [1:0] bresp = 0;
    integer cycle = 0, aw_count = 0, w_count = 0, b_count = 0;
    integer burst_beats = 0, burst_index = 0, completed_bursts = 0;
    integer simultaneous = 0, capacity_wait = 0;
    reg writing = 0, draining = 0, held_aw = 0, saw_capacity = 0;
    reg [63:0] held_awaddr = 0;
    reg [7:0] held_awlen = 0;

    assign awready = !writing && cycle % 7 != 0;
    assign wready = writing && cycle % 5 != 0;

    mygpu_framebuffer_clear #(
        .FB_WIDTH(1600), .FB_HEIGHT(912), .FB_STRIDE_BYTES(6400)
    ) dut (
        .clk(clk), .resetn(resetn), .start(start),
        .clear_color(32'hffaabbcc), .target_base_addr(target),
        .framebuffer_width(width), .framebuffer_height(height),
        .framebuffer_stride_bytes(stride), .busy(busy), .done(done), .error(error),
        .m_axi_awid(), .m_axi_awaddr(awaddr), .m_axi_awlen(awlen),
        .m_axi_awsize(), .m_axi_awburst(), .m_axi_awlock(),
        .m_axi_awcache(), .m_axi_awprot(), .m_axi_awqos(),
        .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(wlast),
        .m_axi_wvalid(wvalid), .m_axi_wready(wready),
        .m_axi_bresp(bresp), .m_axi_bvalid(bvalid), .m_axi_bready(bready),
        .debug_bursts(), .debug_beats(), .debug_aw_stall_cycles(),
        .debug_w_stall_cycles(), .debug_last_bresp()
    );

    always @(posedge clk) begin
        if (!resetn) begin
            cycle = 0; aw_count = 0; w_count = 0; b_count = 0;
            burst_beats = 0; burst_index = 0; completed_bursts = 0;
            simultaneous = 0; capacity_wait = 0;
            writing = 0; draining = 0; held_aw = 0; saw_capacity = 0;
        end else begin
            cycle = cycle + 1;
            if (held_aw && (!awvalid || awaddr !== held_awaddr || awlen !== held_awlen))
                $fatal(1, "clear changed or withdrew held AWVALID");
            held_aw = awvalid && !awready;
            held_awaddr = awaddr; held_awlen = awlen;
            if (awvalid && awready) begin
                if (awaddr !== target + w_count * 16 ||
                    awaddr[11:0] + (32'(awlen) + 1) * 16 > 4096)
                    $fatal(1, "clear address/boundary mismatch addr=%h word=%0d", awaddr, w_count);
                aw_count = aw_count + 1;
                burst_beats = awlen + 1; burst_index = 0; writing = 1;
            end
            if (wvalid && wready) begin
                if (wdata !== {4{32'hffaabbcc}} || wstrb !== 16'hffff ||
                    wlast !== (burst_index == burst_beats - 1))
                    $fatal(1, "clear write payload/last mismatch");
                w_count = w_count + 1; burst_index = burst_index + 1;
                if (wlast) begin
                    writing = 0; completed_bursts = completed_bursts + 1;
                end
            end
            if (bvalid && bready) begin
                if (b_count >= completed_bursts)
                    $fatal(1, "testbench returned B before completed WLAST");
                b_count = b_count + 1;
                if (awvalid && awready) simultaneous = simultaneous + 1;
            end
            if (aw_count - b_count > 1023)
                $fatal(1, "clear response counter capacity exceeded: %0d AW, %0d B", aw_count, b_count);
            if (!draining && completed_bursts == 1023) begin
                saw_capacity = 1;
                capacity_wait = capacity_wait + 1;
                if (capacity_wait == 32) draining = 1;
            end
        end
    end

    always @(negedge clk) begin
        if (!resetn) begin bvalid = 0; bresp = 0; end
        else if (!bvalid || bready) begin
            // Once a VALID is asserted it stays until accepted. Prefer a
            // queued response on AW cycles to exercise simultaneous +/-1.
            bvalid = (draining || inject_error) && completed_bursts > b_count &&
                     (awvalid || cycle % 3 == 0);
            bresp = inject_error && b_count == 0 ? 2'b10 : 2'b00;
        end
    end

    task run_clear;
        begin
            resetn = 0;
            repeat (4) @(negedge clk);
            resetn = 1;
            @(negedge clk); start = 1;
            @(negedge clk); start = 0;
            wait (done); @(negedge clk);
            if (error !== inject_error || busy ||
                w_count != width / 4 * height || aw_count != b_count)
                $fatal(1, "clear retirement mismatch error=%b words=%0d AW=%0d B=%0d", error, w_count, aw_count, b_count);
        end
    endtask

    initial begin
        run_clear;
        if (!saw_capacity || simultaneous == 0 || aw_count <= 1023)
            $fatal(1, "clear capacity/concurrent-response coverage missing AW=%0d simultaneous=%0d", aw_count, simultaneous);
        $display("PASS full native clear: %0d bursts, all 1600x912 pixels, capacity stall/drain, %0d simultaneous AW/B", aw_count, simultaneous);
        @(negedge clk);
        width = 16; height = 16; stride = 64;
        inject_error = 1;
        run_clear;
        $display("PASS clear error response remains latched through complete write/B retirement");
        $finish;
    end
    initial begin
        repeat (1500000) @(posedge clk);
        $fatal(1, "clear capacity watchdog");
    end
endmodule
