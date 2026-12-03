`timescale 1ns / 1ps

module tb_mygpu_vertex_lighting_alu;
    reg clk=0, resetn=0, start=0;
    reg [3:0] operation;
    reg signed [31:0] a,b;
    wire done;
    wire signed [31:0] result;
    always #5 clk=~clk;
    mygpu_vertex_lighting_alu dut(.*);
    localparam [3:0] ADD=0, SUB=1, MUL=2, DIV=3, POW=4,
        DOT_FIRST=5, DOT_ADD=6, DOT_LAST=7, LENGTH=8, DIV_LENGTH=9;
    integer checks=0;

    task automatic run(input [3:0] op, input integer lhs, rhs, expected, tolerance,
                       input integer expected_cycles = -1);
        real delta;
        integer cycles;
        reg [31:0] previous_result;
        begin
            @(negedge clk);
            if (done !== 1'b0) $fatal(1,"completion persisted during idle");
            previous_result=result;
            operation=op; a=lhs; b=rhs; start=1;
            @(negedge clk);
            start=0; operation=ADD; a=0; b=0; cycles=0;
            while (done === 1'b0 && cycles < 2000) begin
                if (result !== previous_result)
                    $fatal(1,"op=%d changed the public result before done at cycle %d",op,cycles);
                @(negedge clk); cycles++;
            end
            delta = $itor(result) - $itor(expected);
            if ($isunknown(result) || done !== 1'b1 || delta > tolerance || delta < -tolerance)
                $fatal(1,"op=%d lhs=%d rhs=%d expected=%d got=%d cycles=%d", op,lhs,rhs,expected,result,cycles);
            if (expected_cycles >= 0 && cycles != expected_cycles)
                $fatal(1,"op=%d expected done at cycle %d, got %d",op,expected_cycles,cycles);
            checks++;
        end
    endtask

    task automatic hold_retired_result(input integer expected_value);
        integer cycle;
        begin
            for (cycle=0;cycle<6;cycle++) begin
                resetn = cycle < 2 || cycle > 3;
                start = !resetn;
                operation = cycle[0] ? ADD : SUB;
                a = cycle+17; b = cycle+1;
                @(negedge clk);
                if (done !== 1'b0 || result !== expected_value || dut.state !== dut.IDLE)
                    $fatal(1,"retired result changed in idle/reset, expected=%d got=%d",expected_value,result);
            end
        end
    endtask

    task automatic check_addsub(input [3:0] op, input integer lhs, rhs);
        longint signed wide;
        integer expected_sum;
        begin
            wide = lhs;
            if (op == ADD) wide = wide + rhs;
            else wide = wide - rhs;
            if (wide > 64'sd2147483647) expected_sum = 32'sh7fffffff;
            else if (wide < -64'sd2147483648) expected_sum = 32'sh80000000;
            else expected_sum = wide[31:0];
            run(op,lhs,rhs,expected_sum,0,0);
        end
    endtask

    task automatic cancel_product(input [3:0] op, input integer lhs, rhs,
                                  input [4:0] phase, input [2:0] destination);
        reg [31:0] previous_result;
        integer cycles;
        begin
            @(negedge clk);
            previous_result=result;
            operation=op; a=lhs; b=rhs; start=1;
            @(negedge clk); start=0;
            cycles=0;
            while ((dut.state !== phase || dut.product_use !== destination) && cycles < 200) begin
                if (done !== 1'b0 || result !== previous_result)
                    $fatal(1,"premature writeback before reset");
                @(negedge clk); cycles++;
            end
            if (dut.state !== phase || dut.product_use !== destination)
                $fatal(1,"missing reset point phase=%d destination=%d",phase,destination);
            resetn=0;
            @(negedge clk); resetn=1;
            repeat (16) begin
                if (dut.state !== dut.IDLE || done !== 1'b0 || result !== previous_result)
                    $fatal(1,"retired cancelled product phase=%d destination=%d",phase,destination);
                @(negedge clk);
            end
            run(MUL,-3,32768,-1,0,11);
        end
    endtask
    integer i, j, base, exponent, expected;
    integer addsub_inputs[0:8];
    real power_reference;
    initial begin
        repeat (16) @(negedge clk);
        resetn=1;
        addsub_inputs[0]=32'sh80000000; addsub_inputs[1]=32'sh80000001;
        addsub_inputs[2]=-1; addsub_inputs[3]=0; addsub_inputs[4]=1;
        addsub_inputs[5]=32'sh0fffffff; addsub_inputs[6]=32'sh10000000;
        addsub_inputs[7]=32'sh7ffffffe; addsub_inputs[8]=32'sh7fffffff;
        for (i=0;i<9;i++) begin
            for (j=0;j<9;j++) begin
                check_addsub(ADD,addsub_inputs[i],addsub_inputs[j]);
                check_addsub(SUB,addsub_inputs[i],addsub_inputs[j]);
            end
        end
        run(MUL,-15*65536,2*65536,-30*65536,0,11);
        run(MUL,32'sh80000000,32'sh80000000,32'sh7fffffff,0);
        // Half-LSB ties round toward positive infinity, including negative inputs.
        run(MUL,3,32767,1,0);  run(MUL,3,32768,2,0);   run(MUL,3,32769,2,0);
        run(MUL,-3,32767,-1,0); run(MUL,-3,32768,-1,0); run(MUL,-3,32769,-2,0);
        // Accumulation places a half LSB immediately across either saturation rail.
        // Undoing the residual also checks that DOT retains the unrounded accumulator.
        run(DOT_FIRST,32'sh7fffffff,65536,32'sh7fffffff,0,11);
        run(DOT_ADD,1,32768,32'sh7fffffff,0,11);
        run(DOT_LAST,-1,98304,32'sh7ffffffe,0,11);
        run(DOT_FIRST,32'sh80000000,65536,32'sh80000000,0,11);
        run(DOT_ADD,-1,32769,32'sh80000000,0,11);
        run(DOT_LAST,1,98305,32'sh80000001,0,11);
        run(DIV,32'sh80000000,65536,32'sh80000000,0);
        run(DIV,500000,0,0,0);
        run(DIV,65536,3*65536,21845,0);
        run(DIV,-65536,3*65536,-21845,0);
        run(DIV,65536,-3*65536,-21845,0);
        // A saturated intermediate dot term cancels exactly before rescaling.
        run(DOT_FIRST,32'sh7fffffff,32'sh7fffffff,32'sh7fffffff,0);
        run(DOT_ADD,-32'sh7fffffff,32'sh7fffffff,0,0);
        run(DOT_LAST,12345,65536,12345,0);
        // Full 65-bit sum of three maximum squares stays positive. Its
        // displayed length saturates; normalization still uses the exact length.
        run(DOT_FIRST,32'sh80000000,32'sh80000000,32'sh7fffffff,0);
        run(DOT_ADD,32'sh80000000,32'sh80000000,32'sh7fffffff,0);
        run(DOT_LAST,32'sh80000000,32'sh80000000,32'sh7fffffff,0);
        run(LENGTH,0,0,32'sh7fffffff,0);
        run(DIV_LENGTH,32'sh80000000,0,-37837,1);
        // A one-LSB normal still has a useful normalized direction.
        run(DOT_FIRST,1,1,0,0); run(DOT_ADD,1,1,0,0); run(DOT_LAST,0,0,0,0);
        run(LENGTH,0,0,1,0);
        run(DIV_LENGTH,1,0,46341,1);
        // Latency is measured from acceptance. Each internal product takes
        // one additional cycle for writeback, also for intermediate POW values.
        run(POW,0,0,65536,0,0);
        run(POW,65536/4,65536/2,65536/2,0,48);
        run(POW,2*65536,3*65536,8*65536,0,38);
        run(POW,4*65536,3*65536+32768,128*65536,0,84);
        run(POW,2*65536,128*65536,32'sh7fffffff,0);
        // Independent real pow oracle in the testbench (fractional
        // spotlight exponents and shininess are both valid GL inputs).
        for (i=1;i<=11;i++) begin
            base=(65536*i)/11;
            for (j=1;j<=10;j++) begin
                exponent=(65536*j*23)/3;
                power_reference = ($itor(base)/65536.0) ** ($itor(exponent)/65536.0);
                expected=$rtoi(power_reference*65536.0+0.5);
                run(POW,base,exponent,expected,20);
            end
        end
        // Reset interrupts a pending operation and suppresses completion.
        @(negedge clk); operation=DIV; a=1200; b=80; start=1;
        @(negedge clk); start=0;
        repeat (7) @(negedge clk);
        resetn=0;
        repeat (3) @(negedge clk);
        resetn=1;
        repeat (65) begin @(negedge clk); if (done) $fatal(1,"stale completion after reset"); end
        run(ADD,1756,3798,5554,0);
        cancel_product(MUL,12345,65536,dut.SCALE,dut.PRODUCT_SCALAR);
        cancel_product(MUL,12345,65536,dut.SATURATE,dut.PRODUCT_SCALAR);
        cancel_product(POW,4*65536,32768,dut.SATURATE,dut.PRODUCT_POW_ACC_FRAC);
        cancel_product(POW,2*65536,3*65536,dut.SATURATE,dut.PRODUCT_POW_ACC_INT);
        cancel_product(POW,2*65536,2*65536,dut.SATURATE,dut.PRODUCT_POW_SQUARE);

        // A request during saturation must be ignored. At the next edge
        // (the first idle cycle) a new request can retire immediately.
        @(negedge clk); operation=MUL; a=4; b=65536; start=1;
        @(negedge clk); start=0;
        repeat (10) @(negedge clk);
        if (dut.state !== dut.SATURATE || done !== 1'b0) $fatal(1,"expected pending MUL");
        operation=ADD; a=100; b=200; start=1;
        @(negedge clk);
        if (done !== 1'b1 || result !== 4 || dut.state !== dut.IDLE) $fatal(1,"MUL writeback lost");
        operation=SUB; a=13; b=6;
        @(negedge clk);
        if (done !== 1'b1 || result !== 7) $fatal(1,"request lost on first idle cycle");
        operation=POW; a=0; b=0;
        @(negedge clk);
        if (done !== 1'b1 || result !== 65536) $fatal(1,"power writeback lost after subtraction");
        operation=ADD; a=32'sh7fffffff; b=1;
        @(negedge clk);
        if (done !== 1'b1 || result !== 32'sh7fffffff) $fatal(1,"saturated sum lost after power");
        start=0;
        @(negedge clk);
        if (done !== 1'b0 || result !== 32'sh7fffffff) $fatal(1,"unexpected extra completion");
        hold_retired_result(32'sh7fffffff);
        run(MUL,-5,65536,-5,0,11);
        hold_retired_result(-5);
        $display("PASS lighting ALU %0d numerical checks and reset",checks);
        $finish;
    end
endmodule
