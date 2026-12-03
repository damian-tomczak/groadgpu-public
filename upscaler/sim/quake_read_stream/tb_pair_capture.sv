`timescale 1ns/1ps
module tb_pair_capture;
    reg ref_clk=0,ref_on=1;always #10 if(ref_on)ref_clk=~ref_clk;
    reg app_clk=0,app_on=1;always #7 if(app_on)app_clk=~app_clk;
    reg rst_n=1,source_closed=0;
    reg [4607:0] source_records=0;
    reg [127:0] source_summary=0;
    wire [511:0] pair_pages;
    pcie_ddr_pair_capture dut(.*);
    integer cases=0,checks=0,k,n,page;
    reg [4607:0] held_records;
    reg [127:0] held_summary;
    reg [767:0] row;
    reg [447:0] body;
    reg [31:0] header;
    task automatic ck(input bit ok,input [511:0] message);
        begin checks=checks+1;if(!ok)$fatal(1,"%0s",message);end
    endtask
    task automatic tick;
        begin @(posedge ref_clk);#2;end
    endtask
    task automatic reset_epoch;
        begin
            ref_on=1;app_on=1;@(negedge ref_clk);rst_n=0;
            source_closed=0;source_records=0;source_summary=0;
            tick();tick();
            ck(pair_pages==={448'd0,32'h01000000,32'h44505031},"Board reset retained an old page");
            @(negedge ref_clk);rst_n=1;
        end
    endtask
    task automatic prepare_bank(input integer seed,input bit complete,input bit failed);
        integer slot,lane;
        begin
            for(slot=0;slot<6;slot=slot+1)
                for(lane=0;lane<24;lane=lane+1)
                    source_records[slot*768+lane*32+:32]=32'hc5000000^(seed<<16)^(slot<<8)^lane;
            source_summary=128'h00600000_04000000_00000006_00000004;
            source_summary[120]=complete;source_summary[121]=failed;
            held_records=source_records;held_summary=source_summary;
        end
    endtask
    task automatic close_and_settle;
        begin
            @(negedge ref_clk);source_closed=1;
            for(k=1;k<=3;k=k+1)begin
                tick();ck(pair_pages[32]===1'b0,"Pair mailbox published before settle");
                ck(pair_pages[511:64]===448'd0,"Unpublished page exposed source data");
            end
            tick();ck(pair_pages[32]===1'b1,"Pair mailbox failed to publish stable bank");
        end
    endtask
    task automatic check_sweeps;
        integer index;
        begin
            // Start at page0 on publication; then verify three exact sweeps.
            for(index=0;index<36;index=index+1)begin
                page=index%12;row=held_records[(page/2)*768+:768];
                body=(page%2) ? {held_summary,row[767:448]} : row[447:0];
                header=32'h01000003|(page<<16);
                header[3]=held_summary[120];header[2]=held_summary[121];
                ck(pair_pages[63:0]==={header,32'h44505031},"Pair page header/order mismatch");
                ck(pair_pages[511:64]===body,"Pair page body mismatch");
                if(index<35)tick();
            end
        end
    endtask
    task automatic done_case;
        begin cases=cases+1;$display("PASS pair_capture_case id=%0d checks=%0d",cases,checks);end
    endtask
    initial begin
        reset_epoch();prepare_bank(1,1,0);
        for(n=0;n<8;n=n+1)begin tick();source_records=source_records^4608'd1;
            ck(pair_pages[32]===1'b0&&pair_pages[511:64]===0,"Open bank fabricated publication");end
        prepare_bank(1,1,0);close_and_settle();check_sweeps();done_case();

        reset_epoch();prepare_bank(2,1,1);
        @(negedge app_clk);app_on=0;
        close_and_settle();check_sweeps();done_case();

        // Producer contract violation after close must not corrupt the held
        // receiver copy; this checks immutability, not general CDC safety.
        source_records=~source_records;source_summary=~source_summary;
        tick();check_sweeps();done_case();

        reset_epoch();prepare_bank(3,0,1);
        source_records[4607:3*768]=0;source_summary[109:104]=6'b000111;
        held_records=source_records;held_summary=source_summary;
        close_and_settle();check_sweeps();done_case();

        reset_epoch();prepare_bank(4,1,0);close_and_settle();check_sweeps();done_case();

        reset_epoch();prepare_bank(5,0,0);@(negedge app_clk);app_on=0;
        for(n=0;n<16;n=n+1)begin tick();ck(pair_pages[32]===0&&pair_pages[511:64]===0,
            "Stopped APP clock fabricated completion");end
        done_case();

        reset_epoch();prepare_bank(6,0,1);
        source_records[0]=1'bx;source_records[1024]=1'bz;
        held_records=source_records;close_and_settle();check_sweeps();done_case();

        reset_epoch();prepare_bank(7,1,0);
        @(negedge ref_clk);ref_on=0;source_closed=1;#100;
        ck(pair_pages[32]===0,"Stopped REF clock fabricated publication");
        source_closed=0;ref_on=1;close_and_settle();check_sweeps();done_case();

        reset_epoch();prepare_bank(8,1,0);
        @(negedge ref_clk);rst_n=0;source_closed=1;tick();tick();
        ck(pair_pages==={448'd0,32'h01000000,32'h44505031},"Reset with closed source published stale data");
        @(negedge ref_clk);rst_n=1;source_closed=0;close_and_settle();check_sweeps();done_case();
        $display("PASS pcie_ddr_pair_capture cases=%0d checks=%0d",cases,checks);$finish;
    end
    initial begin #100000;$fatal(1,"Pair capture test timeout");end
endmodule
