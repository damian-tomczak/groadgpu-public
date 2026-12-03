`timescale 1ns / 1ps

// Boundary values exercise behavior of the sequencer in addition to the
// standalone numerical tests for the ALU.
module tb_mygpu_vertex_lighting_limits;
    reg clk=0, resetn=0, cfg_we=0, start=0;
    reg [7:0] cfg_addr;
    reg [31:0] cfg_wdata;
    wire busy, done;
    wire [31:0] color;
    always #5 clk=~clk;
    mygpu_vertex_lighting dut(.*);
    localparam integer Q=65536;
    task automatic write_word(input integer addr, input integer value);
        @(negedge clk); cfg_we=1; cfg_addr=addr; cfg_wdata=value;
    endtask
    integer checks=0;
    task automatic vertex(input [31:0] expected);
        integer n;
        begin
            @(negedge clk); cfg_we=0; start=1;
            @(negedge clk); start=0;
            if (!busy || done) $fatal(1,"start handshake");
            // A write while busy must not change the material.
            cfg_we=1; cfg_addr=13; cfg_wdata=0;
            @(negedge clk); cfg_we=0;
            n=0;
            while (!done && n<100000) begin @(negedge clk); n++; end
            if (!done || busy || color !== expected)
                $fatal(1,"result=%h expected=%h cycles=%d",color,expected,n);
            @(negedge clk);
            if (done || color !== expected) $fatal(1,"unstable completion");
            checks++;
        end
    endtask

    // Cancel the same instruction at every stage, including after issuing
    // the multiplier. The next vertex reuses material state with no reupload.
    task automatic cancel_multiply(input [2:0] cancel_phase);
        integer n;
        begin
            @(negedge clk); cfg_we=0; start=1;
            @(negedge clk); start=0;
            for (n=0; n<1000 && !(dut.pc == 7 && dut.phase == cancel_phase); n++)
                @(negedge clk);
            if (n == 1000) $fatal(1,"did not reach cancel phase %d",cancel_phase);
            resetn=0;
            @(negedge clk); resetn=1;
            repeat (32) begin
                @(negedge clk);
                if (busy || done || color !== 0) $fatal(1,"stale result after cancel");
            end
        end
    endtask
    integer i;
    initial begin
        repeat(16) @(negedge clk); resetn=1;
        for (i=0;i<224;i++) write_word(i,0);
        write_word(0,1); write_word(4,Q);
        write_word(10,Q); write_word(11,Q); write_word(12,Q); write_word(13,Q);
        write_word(32+3,1); write_word(32+7,Q); write_word(32+8,Q); write_word(32+9,Q);
        write_word(32+16,-Q); write_word(32+18,Q);
        // (65534,32767,0) from the vertex to the light. Saturating the
        // subtraction per component would give (1,1,0) after normalization.
        write_word(1,-32767*Q); write_word(2,-32767*Q); write_word(32,32767*Q);
        vertex(32'hffe4e4e4); // 255 * 2/sqrt(5)
        // The distance exceeds the signed Q16.16 range. With kl=1/65536,
        // brightness is (2/sqrt(5))/(1+sqrt(5)*32767/65536).
        write_word(32+19,1);
        vertex(32'hff6c6c6c);
        // Exactly one LSB in each component; retain direction precision.
        write_word(1,0); write_word(2,0); write_word(32,1); write_word(33,1);
        write_word(32+19,0);
        vertex(32'hffb4b4b4);
        write_word(0,1 | (1<<10)); // reverse normal for back material
        vertex(32'hff000000);
        write_word(0,0); write_word(20,Q/2); write_word(21,0); write_word(22,Q);
        write_word(13,Q/2);
        vertex(32'h808000ff);

        // Alternate branch outcomes across consecutive vertices. PC 22
        // reads the cutoff, PC 25 compares the cone dot to that cutoff,
        // and PC 32 gates the specular term on positive N.L.
        for (i=0;i<224;i++) write_word(i,0);
        write_word(0,1); write_word(6,Q);
        write_word(10,Q/2); write_word(13,Q); write_word(18,Q);
        write_word(34,Q); write_word(39,Q); write_word(43,Q);
        write_word(47,-Q); write_word(48,Q/2);
        vertex(32'hff80ff00);  // center of spotlight
        write_word(47,Q);
        vertex(32'hff000000);  // outside its cone
        write_word(48,-Q);
        vertex(32'hff80ff00);  // disabled cone, same direction
        write_word(32,Q); write_word(34,0);
        vertex(32'hff000000);  // N.L == 0, although N.H > 0

        write_word(32,0); write_word(34,Q);
        cancel_multiply(dut.DECODE);
        cancel_multiply(dut.FETCH);
        cancel_multiply(dut.EXEC);
        cancel_multiply(dut.WAIT_ALU);
        vertex(32'hff80ff00);
        $display("PASS %0d lighting sequencer range/handshake cases",checks);
        $finish;
    end
endmodule
