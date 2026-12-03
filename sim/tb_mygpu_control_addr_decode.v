`timescale 1ns / 1ps

module tb_mygpu_control_addr_decode;
    reg [63:0] addr;
    wire [63:0] local_addr;
    wire control_hit;

    mygpu_control_addr_decode dut (
        .addr(addr),
        .local_addr(local_addr),
        .control_hit(control_hit)
    );

    task expect_hit;
        input [63:0] test_addr;
        input expected;
        begin
            addr = test_addr;
            #1;
            if (control_hit !== expected) begin
                $display("FAIL control decode addr=%h expected=%b got=%b",
                         test_addr, expected, control_hit);
                $finish;
            end
            if (local_addr !== {40'd0, test_addr[23:0]}) begin
                $display("FAIL local address addr=%h local=%h",
                         test_addr, local_addr);
                $finish;
            end
        end
    endtask

    initial begin
        addr = 64'd0;

        expect_hit(64'h0000_0000_00fe_ffff, 1'b0);
        expect_hit(64'h0000_0000_00ff_0000, 1'b1);
        expect_hit(64'h0000_0000_00ff_00ff, 1'b1);
        expect_hit(64'h0000_0000_00ff_0100, 1'b1);
        expect_hit(64'h0000_0000_00ff_0530, 1'b1);
        expect_hit(64'h0000_0000_00ff_0fff, 1'b1);
        expect_hit(64'h0000_0000_00ff_1000, 1'b0);

        expect_hit(64'h0000_0000_0000_ffff, 1'b0);
        expect_hit(64'h0000_0000_0001_0000, 1'b1);
        expect_hit(64'h0000_0000_0001_0530, 1'b1);
        expect_hit(64'h0000_0000_0001_0fff, 1'b1);
        expect_hit(64'h0000_0000_0001_1000, 1'b0);

        $display("PASS 4 KiB control register decode includes fragment probe");
        $finish;
    end
endmodule
