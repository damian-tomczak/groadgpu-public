`timescale 1ns / 1ps
module tb_mygpu_rop_input_observer;
    reg clk=0, resetn=0, flush=0, in_valid=0, out_valid=0;
    reg [511:0] in_data=0;
    wire [511:0] out_data;
    always #5 clk=~clk;
    mygpu_rop_input_observer dut (.*);
    task tick(input bit push, input bit pop, input integer tag);
        @(negedge clk);
        in_valid=push; out_valid=pop; in_data={16{32'h10000000+tag}};
        @(posedge clk); #1;
    endtask
    task reset_queue;
        @(negedge clk); flush=1; in_valid=0; out_valid=0;
        @(negedge clk); flush=0;
    endtask
    initial begin
        repeat(3) @(negedge clk); resetn=1;
        // Multiple outstanding fragments, pointer wrap, full simultaneous
        // push/pop, rejected fragments still consume their input token.
        for(integer i=0;i<32;i++) tick(1,0,i);
        for(integer i=0;i<128;i++) begin
            tick(1,1,i+32);
            if(out_data!=={16{32'h10000000+i}}) $fatal(1,"token mismatch %0d",i);
            tick(0,0,999);
        end
        for(integer i=128;i<160;i++) begin
            tick(0,1,0);
            if(out_data!=={16{32'h10000000+i}}) $fatal(1,"drain mismatch %0d",i);
        end
        tick(0,1,0);
        if(out_data[63:32]!==4) $fatal(1,"missing underflow flag");
        tick(1,0,1); tick(0,1,0);
        if(out_data[63:32]!==4) $fatal(1,"fault not sticky");
        reset_queue();
        for(integer i=0;i<33;i++) tick(1,0,i);
        tick(0,1,0);
        if(out_data[63:32]!==4) $fatal(1,"missing overflow flag");
        reset_queue(); tick(1,0,99); tick(0,1,0);
        if(out_data!=={16{32'h10000063}}) $fatal(1,"flush did not recover");
        $display("PASS PIN1 observer: order, wrap, bubbles, full queue, faults and flush");
        $finish;
    end
    initial begin #100000; $fatal(1,"observer timeout"); end
endmodule
