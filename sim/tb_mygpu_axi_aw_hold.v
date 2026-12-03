`timescale 1ns / 1ps

module tb_mygpu_axi_aw_hold;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg in_valid = 1'b0;
    reg [63:0] in_addr = 64'd0;
    wire in_ready;
    wire out_valid;
    wire [63:0] out_addr;
    reg out_ready = 1'b0;
    integer stall_cycle;

    always #1.25 clk = ~clk;

    mygpu_axi_aw_hold #(
        .ADDR_WIDTH(64)
    ) dut (
        .clk(clk),
        .resetn(resetn),
        .in_valid(in_valid),
        .in_addr(in_addr),
        .in_ready(in_ready),
        .out_valid(out_valid),
        .out_addr(out_addr),
        .out_ready(out_ready)
    );

    task expect_output;
        input expected_valid;
        input [63:0] expected_addr;
        begin
            #0.10;
            if (out_valid !== expected_valid) begin
                $display("FAIL out_valid expected=%0d actual=%0d",
                         expected_valid, out_valid);
                $fatal(1);
            end
            if (expected_valid && out_addr !== expected_addr) begin
                $display("FAIL out_addr expected=%016h actual=%016h",
                         expected_addr, out_addr);
                $fatal(1);
            end
        end
    endtask

    initial begin
        repeat (3) @(posedge clk);
        @(negedge clk);
        resetn = 1'b1;

        // The setup-record address must be registered before VALID appears.
        in_addr = 64'h0000_0000_9100_0000;
        in_valid = 1'b1;
        @(posedge clk);
        expect_output(1'b1, 64'h0000_0000_9100_0000);

        // Backpressure may last arbitrarily long. New input values must not
        // disturb the address already presented to AXI.
        @(negedge clk);
        in_addr = 64'h0000_0000_dead_beef;
        for (stall_cycle = 0; stall_cycle < 5; stall_cycle = stall_cycle + 1) begin
            @(posedge clk);
            expect_output(1'b1, 64'h0000_0000_9100_0000);
        end

        // Complete the AW handshake and verify that VALID drops afterwards.
        @(negedge clk);
        out_ready = 1'b1;
        @(posedge clk);
        expect_output(1'b0, 64'd0);

        // A continuously asserted source repeats its request after the one
        // bubble used to retire the prior transaction.
        @(negedge clk);
        in_addr = 64'h0000_0000_9500_0030;
        @(posedge clk);
        expect_output(1'b1, 64'h0000_0000_9500_0030);
        @(posedge clk);
        expect_output(1'b0, 64'd0);

        @(negedge clk);
        in_valid = 1'b0;
        out_ready = 1'b0;
        @(posedge clk);
        expect_output(1'b0, 64'd0);

        $display("PASS AXI AW hold registers address before VALID and survives backpressure");
        $finish;
    end

endmodule
