`timescale 1ns/1ps
// Functional two-cell APP model, not the encrypted DDR controller or a PHY.
module pair_app_model #(parameter integer ID=0)(
    input wire clk,rst,calibrated,input wire [28:0] addr,input wire [2:0]cmd,
    input wire cmd_en,output wire cmd_ready,
    input wire [255:0]wr_data,input wire [31:0]wr_mask,input wire wr_en,wr_end,
    output wire wr_ready,output reg [255:0]rd_data,output reg rd_valid,rd_end,
    input wire block_cmd,block_data,drop_reads,
    output reg [31:0]commands,writes,reads,output reg command_first,data_first
);
    reg [255:0] cell_a,cell_b,saved_data;
    reg [31:0]saved_mask;
    reg [28:0]saved_addr;
    reg cmd_pending,data_pending,read_pending;
    integer cycles=0,delay=0,lane;
    wire alias_cells=ID==1;
    assign cmd_ready=!rst&&calibrated&&!block_cmd&&!cmd_pending&&!read_pending&&(cycles%5!=2);
    assign wr_ready=!rst&&calibrated&&!block_data&&!data_pending&&(cycles%7!=1);
    always @(posedge clk)begin
        cycles<=cycles+1;
        if(rst)begin
            cell_a<=0;cell_b<=0;saved_data<=0;saved_mask<=0;saved_addr<=0;
            cmd_pending<=0;data_pending<=0;read_pending<=0;
            rd_data<=0;rd_valid<=0;rd_end<=0;commands<=0;writes<=0;reads<=0;
            command_first<=0;data_first<=0;delay<=0;
        end else begin
            rd_valid<=0;rd_end<=0;
            if(cmd_en&&cmd_ready)begin
                if(addr!==29'h00040000&&addr!==29'h01000000)$fatal(1,"Unexpected pair APP word address %h",addr);
                if(cmd!==0&&cmd!==1)$fatal(1,"Unexpected pair APP command");
                commands<=commands+1;saved_addr<=addr;
                if(cmd==0)begin
                    cmd_pending<=1;
                    if(!data_pending&&!(wr_en&&wr_ready))command_first<=1;
                end else begin read_pending<=1;delay<=3;reads<=reads+1;end
            end
            if(wr_en&&wr_ready)begin
                if(wr_end!==1||wr_mask!==0)$fatal(1,"Pair APP write end/mask malformed");
                data_pending<=1;saved_data<=wr_data;saved_mask<=wr_mask;
                if(!cmd_pending&&!(cmd_en&&cmd_ready))data_first<=1;
            end
            if(cmd_pending&&data_pending)begin
                if(alias_cells||saved_addr==29'h00040000)cell_a<=saved_data;
                else cell_b<=saved_data;
                cmd_pending<=0;data_pending<=0;writes<=writes+1;
            end
            if(read_pending&&!drop_reads)begin
                if(delay>0)delay<=delay-1;
                else begin
                    rd_data<=(alias_cells||saved_addr==29'h00040000 ? cell_a:cell_b)^
                        (ID==2 ? {8{32'h04100000}}:256'b0);
                    rd_valid<=1;rd_end<=1;read_pending<=0;
                end
            end
        end
    end
endmodule

module pair_case #(parameter integer ID=0)(output reg finished=0);
    reg clk=0;always #5 clk=~clk;
    reg rst_n=0,app_reset=1,calib_complete=0,manual_dma_fault=0;
    reg block_cmd=0,block_data=0,drop_reads=0,second_epoch=0;
    wire test_busy,test_done,test_pass,test_fail,desc_valid,desc_ready,desc_write;
    wire s_valid,s_ready,s_last,m_valid,m_ready,m_last,status_valid,status_ready;
    wire [3:0]error_code,phase,status_code;
    wire [31:0]first_bad_address,write_beats,read_beats,desc_addr,desc_bytes,s_keep,m_keep,status_bytes;
    wire [15:0]desc_tag,status_tag;
    wire [255:0]s_data,m_data;
    wire dma_fault,dma_busy;
    wire [4607:0]observation_records;
    wire [127:0]observation_summary;
    wire observation_closed;
    wire [255:0]diag_read_expected;wire diag_read_mismatch;
    wire [28:0]app_addr;wire [2:0]app_cmd;
    wire app_en,app_rdy,app_burst,app_wdf_wren,app_wdf_end,app_wdf_rdy;
    wire [255:0]app_wdf_data,app_rd_data;wire [31:0]app_wdf_mask;
    wire app_rd_data_valid,app_rd_data_end;
    wire [31:0]commands,writes,reads;wire command_first,data_first;
    wire injected_data_bad=(ID==15||(ID==17&&!second_epoch)||ID==20||ID==21)&&desc_tag[3:0]==1;
    wire [255:0]observed_data=ID==16&&desc_tag[3:0]==1 ? {m_data[255:8],8'hzz}:
        m_data^(injected_data_bad ? 256'b1:256'b0);
    wire observed_valid=ID==14&&phase==1 ? 1'b1:m_valid;
    wire [31:0]observed_keep=(ID==7||ID==22)&&desc_tag[3:0]==1 ?
        (ID==22 ? 32'hfffffffx:32'hfffffffe):m_keep;
    wire observed_last=ID==8&&desc_tag[3:0]==1 ? 1'b0:m_last;
    wire [15:0]observed_status_tag=ID==5&&desc_tag[3:0]==0 ? status_tag^16'h1:status_tag;
    wire [31:0]observed_status_bytes=ID==6&&desc_tag[3:0]==0 ? 32'd16:status_bytes;
    wire [3:0]observed_status_code=(ID==4&&desc_tag[3:0]==0)||(ID==15&&desc_tag[3:0]==2) ? 4'd1:status_code;
    wire observed_status_valid=ID==13 ? 1'b0:ID==23&&phase==4 ? 1'bx:status_valid;
    wire observed_dma_fault=dma_fault||manual_dma_fault;
    localparam integer DMA_TIMEOUT=ID==12 ? 35:256;
    pcie_ddr_pair_bist #(.TIMEOUT_CYCLES(512),.CALIBRATION_TIMEOUT_CYCLES(40)) dut(
        .clk(clk),.rst_n(rst_n),.app_reset(app_reset),.calib_complete(calib_complete),.dma_fault(observed_dma_fault),
        .test_busy(test_busy),.test_done(test_done),.test_pass(test_pass),.test_fail(test_fail),
        .error_code(error_code),.phase(phase),.first_bad_address(first_bad_address),
        .write_beats(write_beats),.read_beats(read_beats),
        .diag_read_expected(diag_read_expected),.diag_read_mismatch(diag_read_mismatch),
        .desc_valid(desc_valid),.desc_ready(desc_ready),.desc_write(desc_write),.desc_addr(desc_addr),.desc_bytes(desc_bytes),.desc_tag(desc_tag),
        .s_valid(s_valid),.s_ready(s_ready),.s_data(s_data),.s_keep(s_keep),.s_last(s_last),
        .m_valid(observed_valid),.m_ready(m_ready),.m_data(observed_data),.m_keep(observed_keep),.m_last(observed_last),
        .status_valid(observed_status_valid),.status_ready(status_ready),.status_code(observed_status_code),
        .status_tag(observed_status_tag),.status_bytes(observed_status_bytes),
        .observation_records(observation_records),.observation_summary(observation_summary),.observation_closed(observation_closed));
    frame_dma_ddr #(.TIMEOUT_CYCLES(DMA_TIMEOUT)) dma(
        .clk(clk),.rst(app_reset),.init_calib_complete(calib_complete),
        .desc_valid(desc_valid),.desc_ready(desc_ready),.desc_write(desc_write),.desc_addr(desc_addr),.desc_bytes(desc_bytes),.desc_tag(desc_tag),.desc_range_error(1'b0),
        .s_valid(s_valid),.s_ready(s_ready),.s_data(s_data),.s_keep(s_keep),.s_last(s_last),
        .m_valid(m_valid),.m_ready(m_ready),.m_data(m_data),.m_keep(m_keep),.m_last(m_last),
        .status_valid(status_valid),.status_ready(status_ready),.status_code(status_code),.status_tag(status_tag),.status_bytes(status_bytes),
        .fault(dma_fault),.busy(dma_busy),.app_addr(app_addr),.app_cmd(app_cmd),.app_en(app_en),.app_rdy(app_rdy),.app_burst(app_burst),
        .app_wdf_data(app_wdf_data),.app_wdf_mask(app_wdf_mask),.app_wdf_wren(app_wdf_wren),.app_wdf_end(app_wdf_end),.app_wdf_rdy(app_wdf_rdy),
        .app_rd_data(app_rd_data),.app_rd_data_valid(app_rd_data_valid),.app_rd_data_end(app_rd_data_end));
    pair_app_model #(.ID(ID)) model(
        .clk(clk),.rst(app_reset),.calibrated(calib_complete),.addr(app_addr),.cmd(app_cmd),.cmd_en(app_en),.cmd_ready(app_rdy),
        .wr_data(app_wdf_data),.wr_mask(app_wdf_mask),.wr_en(app_wdf_wren),.wr_end(app_wdf_end),.wr_ready(app_wdf_rdy),
        .rd_data(app_rd_data),.rd_valid(app_rd_data_valid),.rd_end(app_rd_data_end),
        .block_cmd(block_cmd),.block_data(block_data),.drop_reads(drop_reads),
        .commands(commands),.writes(writes),.reads(reads),.command_first(command_first),.data_first(data_first));

    integer checks=0,cycles=0,op=0,read_slot=0,accepted_writes=0,accepted_reads=0,completed=0,lane,byte_n,file_fd;
    reg [4607:0]want_records=0;
    reg [767:0]record;
    reg [255:0]want_data,expected,xor_data;
    reg [31:0]bad_bytes,flags;reg [7:0]bad_lanes;
    reg [5:0]valid_mask=0,mismatch_mask=0;
    reg [127:0]saved_summary;reg [4607:0]saved_records;
    function automatic [255:0]pattern(input integer p);
        case(p)
            0:pattern=256'h8385e788443bd10cf679e6ac87f68211184c8bd92632690e31f4cce6dca88290;
            1:pattern=256'haaf5f66368de03e2d2f30dd3353d09bc63680073bfc68ddc6a28aa0188fd892d;
            2:pattern=256'ha06c53f92dd77de798d9e62c9abfb396872f164fee35451bb316c339ae0ea3cf;
            3:pattern=256'hbd497b8c11cc91c624763b565a43cf6fc22f0fc364161baddd9280bb508f9547;
        endcase
    endfunction
    function automatic [31:0]address(input integer operation);
        case(operation)0,1,3,7,9:address=32'h00100000;default:address=32'h04000000;endcase
    endfunction
    function automatic writing(input integer operation);
        writing=operation==0||operation==2||operation==5||operation==7;
    endfunction
    function automatic integer pattern_id(input integer operation);
        case(operation)0,1,3:pattern_id=0;2,4:pattern_id=1;5,6,8:pattern_id=3;default:pattern_id=2;endcase
    endfunction
    function automatic integer expected_error();
        case(ID)
            1,2,15,16,20,21:expected_error=5;
            4,5,6:expected_error=7;7,8,22:expected_error=6;9:expected_error=1;
            10:expected_error=2;11,12:expected_error=3;13:expected_error=4;
            14,23:expected_error=8;18:expected_error=10;default:expected_error=0;
        endcase
    endfunction
    task automatic check(input bit ok,input [511:0]msg);
        begin checks=checks+1;if(!ok)$fatal(1,"case%0d %0s",ID,msg);end
    endtask
    always @(posedge clk)begin
        cycles=cycles+1;
        if(!rst_n)begin
            op=0;read_slot=0;accepted_writes=0;accepted_reads=0;completed=0;
            want_records=0;valid_mask=0;mismatch_mask=0;
        end else if(!app_reset&&!observation_closed)begin
            if(desc_valid&&desc_ready)begin
                check(op<10&&desc_addr===address(op)&&desc_bytes===32&&desc_write===writing(op),"Independent ten-operation descriptor oracle mismatch");
                check(desc_tag===(16'h2000|op|(writing(op)?16'h4000:16'h0)),"Independent operation tag mismatch");
            end
            if(s_valid&&s_ready)begin
                check(s_data===pattern(pattern_id(op))&&s_keep===32'hffffffff&&s_last===1,"Independent write constant/framing mismatch");
                accepted_writes=accepted_writes+1;
            end
            if(observed_valid&&m_ready&&calib_complete===1&&observed_dma_fault===0&&observed_status_valid===0)begin
                expected=pattern(pattern_id(op));
                if(ID==1)begin
                    case(read_slot)0:want_data=pattern(0);1,2:want_data=pattern(1);3:want_data=pattern(3);4,5:want_data=pattern(2);endcase
                end else want_data=expected^(ID==2 ? {8{32'h04100000}}:256'b0);
                if(injected_data_bad)want_data=want_data^256'b1;
                if(ID==16&&read_slot==0)want_data[7:0]=8'hzz;
                check(observed_data===want_data,"Independent actual read data/alias/XOR oracle mismatch");
                if(ID==2)check(observed_data!==pattern(0)&&observed_data!==pattern(1)&&observed_data!==pattern(2)&&observed_data!==pattern(3),"Uniform XOR masqueraded as another pattern");
                xor_data=observed_data^expected;bad_bytes=0;bad_lanes=0;
                for(byte_n=0;byte_n<32;byte_n=byte_n+1)bad_bytes[byte_n]=|xor_data[8*byte_n+:8];
                for(lane=0;lane<8;lane=lane+1)bad_lanes[lane]=|bad_bytes[4*lane+:4];
                flags=0;flags[0]=1;flags[1]=(observed_data!==expected);flags[2]=observed_last;
                flags[3]=calib_complete;flags[4]=observed_dma_fault;flags[5]=app_reset;
                flags[6]=observed_valid;flags[7]=m_ready;flags[8]=observed_status_valid;flags[9]=status_ready;
                flags[13:10]=phase;flags[14]=(observed_keep!==32'hffffffff||observed_last!==1);
                accepted_reads=accepted_reads+1;
                record=0;record[255:0]=observed_data;record[511:256]=expected;
                record[512+:32]=address(op);record[544+:32]=desc_tag|(op<<16)|(read_slot<<20)|(pattern_id(op)<<24);
                record[576+:32]=accepted_writes;record[608+:32]=accepted_reads;
                record[640+:32]=observed_keep;record[672+:32]=flags;record[704+:32]=bad_bytes;record[736+:32]={24'b0,bad_lanes};
                want_records[768*read_slot+:768]=record;valid_mask[read_slot]=1;
                if(observed_data!==expected)mismatch_mask[read_slot]=1;
                read_slot=read_slot+1;
            end
            if(observed_status_valid===1&&status_ready&&observed_status_code===0&&observed_status_tag===desc_tag&&observed_status_bytes===32)begin completed=completed+1;op=op+1;end
        end
        #1;
        check(observation_records===want_records,"Immutable read record scoreboard mismatch");
        check(write_beats===accepted_writes&&read_beats===accepted_reads,"Independent accepted beat counts mismatch");
        check(!app_burst,"Fixed BL8 burst flag changed");
    end
    initial begin
        if(ID==3)begin
            block_cmd=1;wait(!app_reset&&calib_complete);
            do @(posedge clk);while(!(app_wdf_wren&&app_wdf_rdy));
            @(negedge clk);block_cmd=0;
            wait(desc_valid&&desc_write&&desc_tag[3:0]==2);@(negedge clk);block_data=1;
            do @(posedge clk);while(!(app_en&&app_rdy));
            @(negedge clk);block_data=0;
        end
    end
    initial begin
        repeat(4)@(negedge clk);rst_n=1;
        if(ID==19)begin repeat(4)@(negedge clk);app_reset=0;repeat(2)@(negedge clk);app_reset=1;repeat(3)@(negedge clk);end
        app_reset=0;
        if(ID!=9)begin repeat(5)@(negedge clk);calib_complete=1;end
        if(ID==10)begin wait(desc_valid&&desc_ready);@(negedge clk);calib_complete=0;end
        if(ID==11)begin wait(desc_valid&&desc_ready);@(negedge clk);manual_dma_fault=1;end
        if(ID==12)drop_reads=1;
        if(ID==18)begin wait(accepted_reads==1);@(negedge clk);app_reset=1;repeat(4)@(negedge clk);app_reset=0;end
        if(ID==20)begin wait(accepted_reads==1);@(negedge clk);calib_complete=0;end
        if(ID==21)begin wait(accepted_reads==1);@(negedge clk);manual_dma_fault=1;end
        wait(test_done===1);@(negedge clk);
        if(ID==17)begin
            check(error_code===5,"Pre-reset mismatch was missed");
            rst_n=0;app_reset=1;calib_complete=0;repeat(4)@(negedge clk);
            check(observation_records===0&&observation_summary[95:0]===0,"Board reset did not clear records/counts");
            second_epoch=1;rst_n=1;app_reset=0;calib_complete=1;wait(test_done===1);@(negedge clk);
        end
        check(error_code===expected_error(),"First error code/priority oracle mismatch");
        check(first_bad_address===(expected_error()==0||ID==9 ? 32'd0:32'h00100000),"Held first bad address oracle mismatch");
        check(test_pass===(expected_error()==0)&&test_fail===(expected_error()!=0),"Terminal PASS/FAIL inconsistent");
        check(observation_closed===1,"Terminal observation did not close");
        check(observation_summary[31:0]===accepted_writes&&observation_summary[63:32]===accepted_reads,"Summary beat count mismatch");
        check(observation_summary[109:104]===valid_mask&&observation_summary[115:110]===mismatch_mask,"Summary valid/mismatch masks mismatch");
        check(observation_summary[119:116]===completed,"Summary completed operation count mismatch");
        if(ID<=3||ID==16||ID==17||ID==19)begin
            check(accepted_writes==4&&accepted_reads==6&&completed==10,"Full ten-operation sequence incomplete");
            check(observation_summary[120]===1,"Complete sequence was not marked complete");
            if(ID==1)check(mismatch_mask===6'h12,"Alias did not retain both last-writer substitutions");
            if(ID==2)check(mismatch_mask===6'h3f,"Uniform XOR did not affect all six reads");
        end else check(observation_summary[120]===0,"Aborted sequence reported complete");
        if(ID==15)check(error_code===5&&observation_summary[103:100]===7,"Later bad status overwrote first mismatch or lost abort7");
        if(ID==20)check(error_code===5&&observation_summary[103:100]===2,"Later calibration fault overwrote mismatch or lost abort2");
        if(ID==21)check(error_code===5&&observation_summary[103:100]===3,"Later DMA fault overwrote mismatch or lost abort3");
        if(ID==18)check(observation_summary[123]===1&&observation_summary[103:100]===10,"APPreset did not latch reset abort10");
        if(ID==3)check(command_first&&data_first,"Independent command/data acceptance orders not exercised");
        saved_records=observation_records;saved_summary=observation_summary;
        repeat(12)@(negedge clk);
        check(observation_records===saved_records&&observation_summary===saved_summary,"Terminal first error/record changed");
        check(!desc_valid&&!s_valid&&!m_ready&&!status_ready,"Terminal pair test retried traffic");
        file_fd=$fopen($sformatf("pair_records_%0d.txt",ID),"w");
        check(file_fd!=0,"Cannot preserve pair observation fixture");
        $fwrite(file_fd,"summary %032h\nrecords %01152h\n",observation_summary,observation_records);
        $fclose(file_fd);
        finished=1;
        $display("PASS pair_case id=%0d checks=%0d cycles=%0d writes=%0d reads=%0d completed=%0d first=%0d abort=%0d",ID,checks,cycles,accepted_writes,accepted_reads,completed,error_code,observation_summary[103:100]);
    end
endmodule

module tb_pair_bist;
    wire [23:0]finished;
    for(genvar id=0;id<24;id=id+1)begin: cases
        pair_case #(.ID(id)) c(.finished(finished[id]));
    end
    initial begin wait(&finished);$display("PASS pcie_ddr_pair cases=24");$finish;end
    initial begin #2000000;$fatal(1,"Pair BIST global watchdog");end
endmodule
