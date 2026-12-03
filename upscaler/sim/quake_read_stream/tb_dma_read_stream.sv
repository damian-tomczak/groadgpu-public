`timescale 1ns/1ps
module tb_dma_read_stream;
    parameter integer MODE=0;
    GSR GSR(.GSRI(1'b1));
    localparam [31:0] DDR_BASE=32'h04000040;
    localparam [63:0] HOST_BASE=MODE==3?64'h12345000fe0:64'h12345000000;
    localparam integer BYTES=MODE==0?3686400:4096;
    reg s_clk=0,p_clk=0,reset_async=1,s_cancel=0;
    always #7 s_clk=~s_clk;
    always #5 p_clk=~p_clk;
    reg s_arm_valid=0;wire s_arm_ready;reg [31:0] s_arm_addr=DDR_BASE,s_arm_bytes=BYTES;
    reg [511:0] s_arm_header=512'hf102030405060708;
    wire s_done_valid;reg s_done_ready=0;wire [3:0] s_done_error;wire [31:0] s_done_bytes;wire s_busy,s_fault;
    wire burst_desc_valid;reg burst_desc_ready=0;wire burst_desc_write;wire [31:0] burst_desc_addr,burst_desc_bytes;wire [15:0] burst_desc_tag;
    reg burst_m_valid=0;wire burst_m_ready;reg [255:0] burst_m_data=0;reg [31:0] burst_m_keep=32'hffffffff;reg burst_m_last=0;
    reg burst_status_valid=0;wire burst_status_ready;reg [3:0] burst_status_code=0;reg [15:0] burst_status_tag=0;reg [31:0] burst_status_bytes=0;
    reg p_host_valid=0;reg [63:0] p_host_addr=0;reg [31:0] p_host_length_dw=0;reg [7:0] p_host_tag=0;wire p_host_take;
    wire p_native_valid;wire [63:0] p_native_addr;wire [31:0] p_native_length_dw;wire [7:0] p_native_tag;
    reg p_run=1,p_link=1,p_c2h_enable=1,p_queue_empty=1,p_idle=1;
    reg peer_queue_full=0,hold_queue_full=0;
    wire p_queue_full=peer_queue_full||hold_queue_full;
    reg p_ram_req_en=0;reg [63:0] p_ram_req_addr=0;reg [11:0] p_ram_req_len=0;
    wire p_source_select;wire [255:0] p_ram_reply_data;wire p_busy,p_job_active,p_fault;
    taau_dma_read_stream #(.TIMEOUT_CYCLES(5000)) dut(.*);
    integer checks=0,descriptors=0,pulls=0,s_cycle=0,p_cycle=0,native_data_bytes=0;
    reg [31:0] next_ddr_address=DDR_BASE;
    reg [31:0] expected_ddr_base=DDR_BASE;
    reg [63:0] expected_host_base=HOST_BASE;
    integer frame_bytes=BYTES,native_publications=0;
    reg cancel_race_seen=0;
    reg peer_active=0;reg [31:0] peer_addr,peer_bytes,peer_position;reg [15:0] peer_tag;
    reg [31:0] expected_crc=32'hffffffff;
    reg [1023:0] expected_fence;
    reg [511:0] summary;
    function automatic [31:0] crc_byte(input [31:0] state,input [7:0] data);
        reg [31:0] c;integer bitno;
        begin c=state^data;for(bitno=0;bitno<8;bitno=bitno+1)c=c[0]?(c>>1)^32'hedb88320:c>>1;crc_byte=c;end
    endfunction
    function automatic [7:0] pattern(input [31:0] address);
        pattern=(address*32'h17)^(address>>8)^(address>>17)^32'ha5;
    endfunction
    function automatic [255:0] pattern_row(input [31:0] address);
        integer b;begin for(b=0;b<32;b=b+1)pattern_row[b*8+:8]=pattern(address+b);end
    endfunction
    function automatic [255:0] native_order(input [255:0] row);
        integer w,b;begin for(w=0;w<8;w=w+1)for(b=0;b<4;b=b+1)
            native_order[255-w*32-b*8-:8]=row[w*32+b*8+:8];end
    endfunction
    task automatic tick(input integer n);repeat(n)@(negedge p_clk);endtask
    task automatic host_descriptor(input [63:0] address,input [31:0] words);
        begin p_host_addr=address;p_host_length_dw=words;p_host_tag=8'h19;p_host_valid=1;
            #1;if(!p_host_take)$fatal(1,"host descriptor not intercepted");tick(1);p_host_valid=0;end
    endtask
    always @(posedge s_clk)begin
        s_cycle=s_cycle+1;
        burst_desc_ready<=MODE==4?0:s_cycle%7!=0;
        if(burst_desc_valid&&burst_desc_ready)begin
            if(peer_active||burst_desc_write||burst_desc_bytes>1024||burst_desc_bytes==0||burst_desc_addr!=next_ddr_address)
                $fatal(1,"bad DDR descriptor");
            peer_active<=1;peer_addr<=burst_desc_addr;peer_bytes<=burst_desc_bytes;peer_position<=0;peer_tag<=burst_desc_tag;
            descriptors=descriptors+1;next_ddr_address=next_ddr_address+burst_desc_bytes;
        end
        if(burst_m_valid&&burst_m_ready)begin
            burst_m_valid<=0;peer_position<=peer_position+32;
            if(burst_m_last)begin peer_active<=0;burst_status_valid<=1;burst_status_tag<=peer_tag;
                burst_status_bytes<=peer_bytes;if(MODE==2)burst_status_code<=1;
                if(MODE==9)burst_status_tag<=peer_tag+1;
                if(MODE==10)burst_status_bytes<=peer_bytes+32;end
        end
        if(peer_active&&!burst_m_valid&&s_cycle%5!=0)begin
            burst_m_valid<=1;burst_m_data<=pattern_row(peer_addr+peer_position);burst_m_last<=MODE==8?peer_position+64==peer_bytes:peer_position+32==peer_bytes;
            if(MODE==7)burst_m_keep<=32'hfffffffe;
        end
        if(burst_status_valid&&burst_status_ready)burst_status_valid<=0;
    end
    always @(posedge p_clk)begin
        p_cycle=p_cycle+1;
        peer_queue_full<=p_cycle%19<3;
        if(p_native_valid)native_publications=native_publications+1;
        if(MODE>=18&&MODE<=20&&p_host_valid&&p_native_valid)
            $fatal(1,"host tuple must bubble native publication");
    end
    // Hold a filled bank at the public queue boundary, then present the host
    // tuple in the very cycle native RC would otherwise accept its descriptor.
    task automatic concurrent_fence(input [63:0] address,input [31:0] words);
        begin
            while(dut.p_state!=3)tick(1);
            while(peer_queue_full)tick(1);
            p_host_addr=address;p_host_length_dw=words;p_host_tag=8'h1a;p_host_valid=1;
            hold_queue_full=0;
            #1;
            if(!p_host_take||p_native_valid||native_publications!=0)
                $fatal(1,"concurrent host tuple did not veto publication");
            tick(1);p_host_valid=0;
            // Let combinational VALID recover before the public peer samples
            // it. Otherwise the peer can skip the immediately accepted offer.
            #1;
            if(MODE==18)begin
                if(p_fault||s_fault)$fatal(1,"valid concurrent fence faulted");
            end else begin
                tick(20);
                if(!p_fault||!s_fault||!s_done_valid||native_publications!=0||p_native_valid)
                    $fatal(1,"invalid concurrent fence was not sticky before publication");
            end
        end
    endtask
    task automatic consume_native;
        reg [63:0] addr;integer bytes,offset,rows,row,part,b;reg fence;
        reg [255:0] actual_expected,cur,prev,cpurow;
        begin
            while(!p_native_valid)begin tick(1);if(p_fault||s_fault)$fatal(1,"fault awaiting native p=%d s=%d state=%d error=%d publications=%d bytes=%d",p_fault,s_fault,dut.p_state,dut.p_error,native_publications,native_data_bytes);end
            addr=p_native_addr;bytes=p_native_length_dw*4;fence=addr==64'h43210000400;
            if(bytes>1024||bytes==0||(addr&4095)+bytes>4096)$fatal(1,"invalid native descriptor");
            if(fence&&bytes!=128)$fatal(1,"bad fence size");
            p_idle=0;p_queue_empty=0;tick(1);
            if(!fence)native_data_bytes=native_data_bytes+bytes;
            if(!p_source_select)$fatal(1,"source not selected");
            offset=0;
            while(offset<bytes)begin
                part=MODE==16?(bytes-offset>1024?1024:bytes-offset):(bytes-offset>128?128:bytes-offset);rows=part/32;
                p_ram_req_addr=addr+offset;p_ram_req_len=part/4;p_ram_req_en=1;tick(1);p_ram_req_en=0;
                tick(2);
                for(row=0;row<=rows;row=row+1)begin
                    actual_expected=0;
                    if(row<rows)begin
                        if(fence)cpurow=expected_fence[(offset+row*32)*8+:256];
                        else cpurow=pattern_row(expected_ddr_base+(addr-expected_host_base)+offset+row*32);
                        cur=native_order(cpurow);actual_expected[127:0]=~cur[255:128];
                    end
                    if(row>0)begin
                        if(fence)cpurow=expected_fence[(offset+(row-1)*32)*8+:256];
                        else cpurow=pattern_row(expected_ddr_base+(addr-expected_host_base)+offset+(row-1)*32);
                        prev=native_order(cpurow);actual_expected[255:128]=~prev[127:0];
                    end
                    if(p_ram_reply_data!==actual_expected)$fatal(1,"raw phase mismatch addr=%h offset=%d row=%d got=%h expected=%h phase=%d",addr,offset,row,p_ram_reply_data,actual_expected,dut.pull_phase);
                    if(MODE==15&&row==1&&offset==0)p_run=0;
                    checks=checks+1;tick(1);
                end
                tick(3);offset=MODE==15?bytes:offset+part;pulls=pulls+1;
            end
            // Native status intentionally lags source completion and TX WAIT.
            tick(4);if(!p_source_select)$fatal(1,"ownership released before native drain");
            p_idle=1;p_queue_empty=1;tick(4);
        end
    endtask
    // Observe the public-domain completion crossing, then cancel between its
    // capture edge and the following decode edge. No internal state is forced.
    initial if(MODE==23)begin
        wait(!reset_async);
        @(negedge s_clk);
        while(dut.done_s2==dut.done_seen)@(negedge s_clk);
        @(posedge s_clk);@(negedge s_clk);
        if(s_done_valid)$fatal(1,"completion decoded before local pending boundary");
        s_cancel=1;cancel_race_seen=1;
    end
    integer pos,b;
    reg [31:0] summary_crc;
    task automatic build_expected_fence;
        begin
            expected_crc=32'hffffffff;
            for(pos=0;pos<frame_bytes;pos=pos+1)begin
                expected_crc=crc_byte(expected_crc,pattern(expected_ddr_base+pos));
                if((^expected_crc)===1'bx)$fatal(1,"oracle unknown position=%d",pos);
            end
            expected_crc=~expected_crc;
            summary=0;summary[31:0]=32'h36534654;summary[95:64]=frame_bytes;summary[127:96]=expected_crc;
            summary_crc=32'hffffffff;
            for(pos=0;pos<64;pos=pos+1)summary_crc=crc_byte(summary_crc,summary[pos*8+:8]);
            summary[511:480]=~summary_crc;expected_fence={summary,s_arm_header};
        end
    endtask
    initial begin
        build_expected_fence();
        $display("oracle crc=%h summary=%h",expected_crc,summary);
        if(MODE==13)s_arm_addr=32'hffffffe0;
        tick(8);reset_async=0;tick(8);
        while(!s_arm_ready)@(negedge s_clk);s_arm_valid=1;@(negedge s_clk);s_arm_valid=0;
        tick(8);
        if(MODE==13)begin if(!s_fault||!s_done_valid||descriptors)$fatal(1,"DDR overflow not rejected before memory");end
        else if(MODE==1)begin s_cancel=1;tick(12);if(!s_fault||!p_fault||!s_done_valid)$fatal(1,"cancel not sticky");end
        else begin
            if(s_arm_ready)$fatal(1,"active ARM admitted another job");
            // A3072-byte readiness poll still belongs to the legacy mailbox.
            p_host_addr=64'h43210000400;p_host_length_dw=768;p_host_valid=1;#1;
            if(p_host_take||p_source_select)$fatal(1,"armed control poll stolen");tick(1);p_host_valid=0;
            if(MODE==21)begin
                host_descriptor(64'hffffffffffffffe0,BYTES/4);tick(20);
                if(!p_fault||!s_fault||!s_done_valid||descriptors||native_publications)
                    $fatal(1,"64-bit host-end overflow was not rejected before DDR");
            end else if(MODE==12)begin
                host_descriptor(HOST_BASE,BYTES/4+8);tick(20);
                if(!p_fault||!s_done_valid||descriptors)$fatal(1,"wrong full-job length not rejected");
            end else if(MODE==14)begin
                host_descriptor(HOST_BASE,BYTES/4);tick(2);host_descriptor(HOST_BASE,BYTES/4);tick(20);
                if(!p_fault||!s_done_valid)$fatal(1,"early second job not rejected");
            end else begin
            if(MODE>=18&&MODE<=20)hold_queue_full=1;
            host_descriptor(HOST_BASE,BYTES/4);
            if(MODE==18)concurrent_fence(64'h43210000400,32);
            else if(MODE==19)concurrent_fence(64'h43210000400,31);
            else if(MODE==20)concurrent_fence(HOST_BASE+1024,32);
            else begin tick(2);host_descriptor(64'h43210000400,32);end
            if(MODE==19||MODE==20)begin
                if(native_publications||p_native_valid)$fatal(1,"fault allowed a delayed native publication");
            end else if(MODE==2||MODE==7||MODE==8||MODE==9||MODE==10)begin tick(300);if(!s_fault||!p_fault||!s_done_valid)$fatal(1,"DDR response error not sticky");end
            else if(MODE==4)begin tick(8000);if(!s_fault||!p_fault||!s_done_valid||descriptors!=0)$fatal(1,"descriptor timeout not sticky");end
            else if(MODE==5)begin
                host_descriptor(64'h43210000400,32);tick(20);
                if(!p_fault||!s_done_valid)$fatal(1,"duplicate fence not rejected");
            end
            else if(MODE==6)begin
                tick(20);p_run=0;tick(20);
                if(!p_fault||!s_done_valid)$fatal(1,"run loss not sticky");
            end
            else if(MODE==11)begin
                tick(20);reset_async=1;peer_active=0;burst_m_valid=0;burst_status_valid=0;tick(5);reset_async=0;tick(12);
                if(s_fault||p_fault||s_busy||p_busy||p_source_select)$fatal(1,"common reset did not clear ownership");
            end
            else if(MODE==15)begin
                consume_native();tick(20);
                if(!p_fault||!s_done_valid||!p_source_select)$fatal(1,"mid-tail fault did not preserve quarantine");
            end
            else begin
                while(native_data_bytes<BYTES)consume_native();
                consume_native();tick(20);
                if(MODE==23)begin
                    if(!cancel_race_seen||!s_fault||!p_fault||!s_done_valid||s_done_error!=5||s_done_bytes!=0||s_arm_ready)
                        $fatal(1,"cancel did not retain priority over captured completion");
                    if(dut.payload_crc!==expected_crc)$fatal(1,"completion race occurred before full payload");
                end else begin
                if(!s_done_valid||s_done_error||s_done_bytes!=BYTES||s_fault||p_fault||p_source_select)$fatal(1,"completion mismatch");
                if(dut.payload_crc!==expected_crc)$fatal(1,"whole-payload CRC differs");
                s_done_ready=1;repeat(3)@(negedge s_clk);s_done_ready=0;
                if(!s_arm_ready)$fatal(1,"next job not admitted");
                if(MODE==17||MODE==22)begin
                    if(MODE==22)begin
                        frame_bytes=8192;expected_ddr_base=DDR_BASE+32'h40000;
                        expected_host_base=HOST_BASE+64'h2000fe0;
                        s_arm_addr=expected_ddr_base;s_arm_bytes=frame_bytes;
                        s_arm_header=512'h0123456789abcdeffedcba9876543210;
                        build_expected_fence();
                    end
                    descriptors=0;next_ddr_address=expected_ddr_base;native_data_bytes=0;
                    s_arm_valid=1;@(negedge s_clk);s_arm_valid=0;tick(8);
                    host_descriptor(expected_host_base,frame_bytes/4);tick(2);host_descriptor(64'h43210000400,32);
                    while(native_data_bytes<frame_bytes)consume_native();consume_native();tick(20);
                    if(!s_done_valid||s_done_error||s_done_bytes!=frame_bytes||s_fault||p_fault)
                        $fatal(1,"second epoch without reset failed");
                    if(dut.payload_crc!==expected_crc)$fatal(1,"second epoch CRC reused old metadata");
                end
                end
            end
        end
        end
        $display("READ_STREAM_PASS mode=%0d checks=%0d bytes=%0d descriptors=%0d pulls=%0d",MODE,checks,BYTES,descriptors,pulls);$finish;
    end
    initial begin #30000000;$fatal(1,"test watchdog");end
endmodule
