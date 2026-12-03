`timescale 1ns/1ps
// Native packet integration fixture. The spatial engine is replaced only by
// the typed completion fixture. Real mailbox, CRC, payload adapter, history,
// backend prefetch and synchronous RAM are exercised end to end.
module tb_stream_control;
`ifdef READ_BATCH_PREFETCH_DISABLED
    localparam integer PREFETCH_ENABLE=0;
`else
    localparam integer PREFETCH_ENABLE=1;
`endif
`ifdef READ_BATCH_FALLING_CDC
    localparam integer FAST_P_CLOCK_FALLING_CDC=1;
`else
    localparam integer FAST_P_CLOCK_FALLING_CDC=0;
`endif
`ifdef OFFICIAL_SDPB
    GSR GSR(.GSRI(1'b1));
`endif
    reg p_clk=0,sys_clk_p=0,enable_p_clk=1;
    always #5 if(enable_p_clk)p_clk=~p_clk;always #10 sys_clk_p=~sys_clk_p;
    reg rst_n=0,p_reset=1,h2c_valid=0,c2h_valid=0,ram_req_en=0;
    reg [63:0] h2c_addr=64'h1234567800000400,c2h_addr=64'habcdef0000000400,ram_req_addr=0;
    reg [31:0] h2c_length_dw=768,c2h_length_dw=768;
    reg [11:0] ram_req_len=0;
    reg [31:0] packet[0:767],received[0:767];
    wire [255:0] ram_reply_data;reg [255:0] native_ram_data;
    reg model_active=0;integer model_age=0,model_rows=0,model_first=0;
    wire native_ram_valid=model_active&&model_age>=1&&model_age<=model_rows;
    reg capture_d1=0,capture_d2=0;reg [127:0] previous_half;
    integer received_rows=0,checks=0,packets=0,polls=0,frames=0,pcycles=0,bcycles=0;
    reg [63:0] nonce=64'h12345678abcdef01,packet_sequence=0;
    integer descriptor_hold=1;reg corrupt_crc=0;
    wire stream_arm_valid,stream_arm_ready,stream_done_valid,stream_done_ready;
    wire stream_busy,stream_fault,stream_header_valid;
    wire [31:0] stream_arm_addr,stream_arm_bytes,stream_done_bytes;
    wire [3:0] stream_done_error;
    wire [511:0] stream_header;
    wire service_failed;
    reg memory_fault=0,inject_partial_error=0;
    integer memory_requests=0,foreground_reads=0,overlap_requests=0,prefetch_reads=0;
    reg [31:0] output_base,output_end;
    function automatic [63:0] memory_value(input [31:0] address);
        memory_value={address^32'h9e3779b9,address^32'h53a9c17d};
    endfunction
    wire req_valid,req_write,rsp_ready;wire [31:0] req_addr;wire [63:0] req_data;wire [7:0] req_mask;
    reg pending=0,rsp_valid=0;reg [63:0] pending_data=0,rsp_data=0;
    integer delay_count=0,backend_commands=0,issue_wait_cycles=0;
    wire req_ready=!pending&&!rsp_valid&&(bcycles%5!=0);
    wire backend_idle=dut.u_backend.backend_idle;
    wire [5:0] backend_state=dut.u_backend.state;
    wire burst_desc_valid,burst_desc_write,burst_desc_ready;
    wire [31:0] burst_desc_addr,burst_desc_bytes;
    wire [15:0] burst_desc_tag;
    wire burst_s_valid,burst_s_ready,burst_s_last;
    wire [255:0] burst_s_data;
    wire [31:0] burst_s_keep;
    reg burst_m_valid=0,burst_m_last=0;
    wire burst_m_ready;
    reg [255:0] burst_m_data=0;
    reg [31:0] burst_m_keep=0;
    wire burst_status_valid,burst_status_ready;
    reg [31:0] active_address=0,active_bytes=0,active_offset=0;
    reg [15:0] active_tag=0;
    integer memory_state=0,burst_descriptors=0,burst_reads=0,burst_writes=0;
    reg [255:0] uploaded_rows[0:2];
    localparam [31:0] UPLOAD_BASE=32'h04000040;
    wire burst_peer_busy=memory_state!=0||burst_m_valid;
    assign burst_desc_ready=memory_state==0&&(bcycles%5!=0);
    assign burst_s_ready=memory_state==1&&(bcycles%3!=0);
    assign burst_status_valid=memory_state==3;
    reg desc_stalled=0,write_stalled=0,read_stalled=0;
    reg [80:0] held_descriptor;
    reg [288:0] held_write,held_read;
    reg [31:0] expected_offset,range_start,range_total;
    integer chunk_index,chunk_count,left_bytes,chunk_bytes,before_descriptors;
    taau_read_batch_live_service #(.MEMORY_BYTES(33'd1073741824),
        .TIMEOUT_CYCLES(50000),.REPLY_PREFETCH_ENABLE(PREFETCH_ENABLE),
        .FAST_P_CLOCK_FALLING_CDC(FAST_P_CLOCK_FALLING_CDC),
        .DIRECT_OUTPUT_ENABLE(1),.DOUBLE_REPLY_BUFFER(1),
        .ENGINE_BURST_ENABLE(1),.HOST_BURST_ENABLE(1),.READ_RANGE_ENABLE(1),.MEMORY_PROBE_ENABLE(0),.READ_STREAM_ENABLE(1),.HOST_WIDE_WRITE_ENABLE(1)) dut(
      .sys_clk_p(sys_clk_p),.rst_n(rst_n),.p_clk(p_clk),.p_reset(p_reset),
      .h2c_valid(h2c_valid),.h2c_addr(h2c_addr),.h2c_length_dw(h2c_length_dw),
      .c2h_valid(c2h_valid),.c2h_addr(c2h_addr),.c2h_length_dw(c2h_length_dw),
      .ram_req_en(ram_req_en),.ram_req_addr(ram_req_addr),.ram_req_len(ram_req_len),
      .native_ram_data(native_ram_data),.native_ram_valid(native_ram_valid),.ram_reply_data(ram_reply_data),
      .memory_ready(1'b1),.memory_fault(memory_fault),.memory_busy(burst_peer_busy),
      .mem_req_valid(req_valid),.mem_req_ready(req_ready),.mem_req_write(req_write),.mem_req_addr(req_addr),.mem_req_wdata(req_data),.mem_req_wstrb(req_mask),
      .mem_rsp_valid(rsp_valid),.mem_rsp_ready(rsp_ready),.mem_rsp_rdata(rsp_data),.mem_rsp_error(inject_partial_error),
      .burst_desc_valid(burst_desc_valid),.burst_desc_ready(burst_desc_ready),.burst_desc_write(burst_desc_write),
      .burst_desc_addr(burst_desc_addr),.burst_desc_bytes(burst_desc_bytes),.burst_desc_tag(burst_desc_tag),
      .burst_s_valid(burst_s_valid),.burst_s_ready(burst_s_ready),.burst_s_data(burst_s_data),
      .burst_s_keep(burst_s_keep),.burst_s_last(burst_s_last),
      .burst_m_valid(burst_m_valid),.burst_m_ready(burst_m_ready),.burst_m_data(burst_m_data),
      .burst_m_keep(burst_m_keep),.burst_m_last(burst_m_last),
      .burst_status_valid(burst_status_valid),.burst_status_ready(burst_status_ready),.burst_status_code(4'd0),
      .burst_status_tag(active_tag),.burst_status_bytes(active_bytes),.stream_arm_valid(stream_arm_valid),
.stream_arm_ready(stream_arm_ready),
.stream_arm_addr(stream_arm_addr),
.stream_arm_bytes(stream_arm_bytes),
.stream_done_valid(stream_done_valid),
.stream_done_ready(stream_done_ready),
.stream_done_error(stream_done_error),
.stream_done_bytes(stream_done_bytes),
.stream_busy(stream_busy),
.stream_fault(stream_fault),
.stream_header_valid(stream_header_valid),
.stream_header(stream_header),
.service_failed(service_failed));
    initial begin
        #1;
        if(dut.u_packet.u_mailbox.FAST_P_CLOCK_FALLING_CDC != FAST_P_CLOCK_FALLING_CDC)
            $fatal(1,"Wrapper did not propagate the mailbox CDC selection");
    end
    function automatic [31:0] swap32(input [31:0] d);swap32={d[7:0],d[15:8],d[23:16],d[31:24]};endfunction
    function automatic [31:0] crc_byte(input [31:0] old,input [7:0] value);
        reg [31:0] c;integer n;begin c=old^value;for(n=0;n<8;n=n+1)c=c[0]?(c>>1)^32'hedb88320:c>>1;crc_byte=c;end
    endfunction
    function automatic [31:0] packet_crc(input bit response);
        reg [31:0] c,v;integer w,b;begin c=32'hffffffff;
            for(w=0;w<768;w=w+1)begin v=w==14?0:(response?received[w]:packet[w]);for(b=0;b<4;b=b+1)c=crc_byte(c,v[8*b+:8]);end
            packet_crc=~c;
        end
    endfunction
    // Independent native-RAM timing model: native valid leads useful halves by
    // one/two clocks, DWORD lanes descend. It never observes the mailbox state.
    integer lane,row;
    always @*begin
        native_ram_data=0;
        if(model_active&&model_age>=2&&model_age<model_rows+2)begin
            row=model_first+model_age-2;
            for(integer l=0;l<4;l=l+1)native_ram_data[127-32*l-:32]=swap32(packet[row*8+l]);
        end
        if(model_active&&model_age>=3&&model_age<=model_rows+2)begin
            row=model_first+model_age-3;
            for(integer l=0;l<4;l=l+1)native_ram_data[255-32*l-:32]=swap32(packet[row*8+4+l]);
        end
    end
    always @(posedge p_clk)begin
        pcycles=pcycles+1;if(pcycles>5000000)$fatal(1,"native watchdog front=%d back=%d",dut.u_packet.state,backend_state);
        if(p_reset)begin model_active<=0;capture_d1<=0;capture_d2<=0;end
        else begin
            capture_d1<=native_ram_valid;capture_d2<=capture_d1;previous_half<=ram_reply_data[127:0];
            if(capture_d2)begin
                if(received_rows>=96)$fatal(1,"extra native row");
                for(integer l=0;l<4;l=l+1)begin
                    received[received_rows*8+l]=swap32(~previous_half[127-32*l-:32]);
                    received[received_rows*8+4+l]=swap32(~ram_reply_data[255-32*l-:32]);
                end
                received_rows=received_rows+1;
            end
            if(model_active)begin
                if(model_age==model_rows+2)model_active<=0;else model_age<=model_age+1;
            end
            if(ram_req_en)begin
                if(model_active)$fatal(1,"test overlapping native pull");
                model_active<=1;model_age<=0;model_rows<=ram_req_len/8;model_first<=(ram_req_addr[13:0]-c2h_addr[13:0])/32;
            end
            // This is a pure data hook: passthrough remains bit-exact whenever
            // the descriptor did not select an already complete reply.
            if(!dut.u_packet.u_mailbox.serve_reply)begin checks=checks+1;if(ram_reply_data!==native_ram_data)$fatal(1,"native passthrough changed");end
        end
    end
    always @(posedge sys_clk_p)begin
        bcycles<=bcycles+1;
        if(dut.u_packet.board_reset)begin
            memory_state<=0;burst_m_valid<=0;
            desc_stalled<=0;write_stalled<=0;read_stalled<=0;
        end else begin
            if(req_valid)$fatal(1,"wide host path issued scalar DDR request");
            if(dut.u_packet.cmd_valid&&dut.u_packet.cmd_ready)backend_commands<=backend_commands+1;
            if(desc_stalled&&(!burst_desc_valid||
                {burst_desc_write,burst_desc_addr,burst_desc_bytes,burst_desc_tag}!==held_descriptor))
                $fatal(1,"wrapper burst descriptor changed under backpressure");
            if(write_stalled&&(!burst_s_valid||{burst_s_data,burst_s_keep,burst_s_last}!==held_write))
                $fatal(1,"wrapper write beat changed under backpressure");
            if(read_stalled&&(!burst_m_valid||{burst_m_data,burst_m_keep,burst_m_last}!==held_read))
                $fatal(1,"memory peer changed held read beat");
            desc_stalled<=burst_desc_valid&&!burst_desc_ready;
            held_descriptor<={burst_desc_write,burst_desc_addr,burst_desc_bytes,burst_desc_tag};
            write_stalled<=burst_s_valid&&!burst_s_ready;
            held_write<={burst_s_data,burst_s_keep,burst_s_last};
            read_stalled<=burst_m_valid&&!burst_m_ready;
            held_read<={burst_m_data,burst_m_keep,burst_m_last};
            if(burst_desc_valid&&burst_desc_ready)begin
                if(burst_desc_addr[4:0]!=0||burst_desc_bytes<32||burst_desc_bytes>3008||
                   burst_desc_bytes[4:0]!=0||(burst_desc_addr<32'h04000000||{1'b0,burst_desc_addr}+{1'b0,burst_desc_bytes}>33'h004384080))
                    $fatal(1,"wrapper burst range invalid");
                active_address<=burst_desc_addr;active_bytes<=burst_desc_bytes;
                active_tag<=burst_desc_tag;active_offset<=0;
                memory_state<=burst_desc_write?1:2;
                burst_descriptors<=burst_descriptors+1;
                if(burst_desc_write)burst_writes<=burst_writes+1;
                else burst_reads<=burst_reads+1;
            end
            if(burst_s_valid&&burst_s_ready)begin
                if(active_address!=UPLOAD_BASE||active_bytes!=96||burst_s_keep!==32'hffffffff||
                   burst_s_last!==(active_offset+32==active_bytes))$fatal(1,"wrapper write span/mask/last");
                for(integer lane_index=0;lane_index<4;lane_index=lane_index+1)
                    if(burst_s_data[64*lane_index+:64]!==memory_value(active_address+active_offset+8*lane_index))
                        $fatal(1,"native WRITE bytes changed through payload adapter");
                uploaded_rows[active_offset/32]<=burst_s_data;
                if(active_offset+32==active_bytes)memory_state<=3;
                else active_offset<=active_offset+32;
            end
            if(memory_state==2&&!burst_m_valid&&bcycles%4!=0)begin
                burst_m_valid<=1;burst_m_last<=active_offset+32==active_bytes;
                burst_m_keep<=32'hffffffff;
                if(active_address==UPLOAD_BASE)
                    burst_m_data<=uploaded_rows[active_offset/32];
                else for(integer lane_index=0;lane_index<4;lane_index=lane_index+1)
                    burst_m_data[64*lane_index+:64]<=memory_value(active_address+active_offset+8*lane_index);
            end
            if(burst_m_valid&&burst_m_ready)begin
                burst_m_valid<=0;
                if(active_offset+32==active_bytes)memory_state<=3;
                else active_offset<=active_offset+32;
            end
            if(burst_status_valid&&burst_status_ready)memory_state<=0;
        end
    end
    task tick(input integer n);repeat(n)@(negedge p_clk);#1;endtask
    task build(input [15:0] op,input [31:0] bytes,input [31:0] offset,input [31:0] a0);
        begin
            packet_sequence=packet_sequence+1;for(integer i=0;i<768;i=i+1)packet[i]=0;
            packet[0]=32'h36514d54;packet[1]=32'h60000|op;packet[2]=nonce[31:0];packet[3]=nonce[63:32];
            packet[4]=packet_sequence[31:0];packet[5]=packet_sequence[63:32];packet[7]=bytes;packet[8]=offset;packet[10]=a0;
        end
    endtask
    task native_read(input integer total,input integer burst);
        integer first,count;
        begin
            received_rows=0;c2h_length_dw=total*8;c2h_valid=1;tick(descriptor_hold);c2h_valid=0;tick(2);
            for(first=0;first<total;first=first+count)begin
                count=(total-first<burst)?total-first:burst;
                ram_req_addr=c2h_addr+first*32;ram_req_len=count*8;ram_req_en=1;tick(1);ram_req_en=0;tick(count+4+(first%3));
            end
            tick(4);checks=checks+1;if(received_rows!=total)$fatal(1,"native row count%0d expected%0d",received_rows,total);
            polls=polls+1;
        end
    endtask
    task echo_check(input integer words);
        begin for(integer i=0;i<words;i=i+1)begin checks=checks+1;if(received[i]!==~packet[i])$fatal(1,"mixed/stale native echo word%0d got%h want%h",i,received[i],~packet[i]);end end
    endtask
    task send;
        begin
            packet[14]=packet_crc(0);if(corrupt_crc)packet[14]=packet[14]^1;h2c_length_dw=768;h2c_valid=1;tick(descriptor_hold);h2c_valid=0;tick(4);
            native_read(96,4);echo_check(768);packets=packets+1;
        end
    endtask
    task response(input [31:0] status,input [31:0] bytes);
        integer attempts;
        begin
            attempts=0;
            while(received[0]!=32'h36524d54&&attempts<2000)begin
                tick(attempts%7);native_read(96,1+(attempts%32));attempts=attempts+1;
                if(received[0]!=32'h36524d54)echo_check(768);
            end
            checks=checks+1;
            if(received[0]!=32'h36524d54)$fatal(1,"no complete reply state%0d backend%0d fault%0d reqpending%0d",dut.u_packet.state,backend_state,dut.u_packet.u_mailbox.fault_p,dut.u_packet.request_pending);
            if(received[1]!==packet[1]||received[2]!==packet[2]||received[3]!==packet[3]||received[4]!==packet[4]||received[5]!==packet[5]||received[6]!==status||received[7]!==bytes||received[8]!==packet[8]||received[9]!==0||received[15]!==0||received[14]!==packet_crc(1))$fatal(1,"reply identity/CRC/metadata gotstatus%0d bytes%0d",received[6],received[7]);
            for(integer i=64+bytes;i<3072;i=i+1)begin checks=checks+1;if(received[i/4][8*(i%4)+:8]!==0)$fatal(1,"nonzero replypadding%0d",i);end
            tick(8);
        end
    endtask
    task simple(input [15:0] op);begin build(op,0,0,0);send();response(2,0);end endtask
    task configure;
        begin
            build(5,80,0,0);packet[16]=1;
            packet[18]=32'h100000;packet[19]=2560;packet[20]=32'h100000;
            packet[21]=32'h200000;packet[22]=2560;packet[23]=32'h100000;
            packet[24]=32'h400000;packet[25]=10240;packet[26]=32'h800000;
            packet[27]=32'hc00000;packet[28]=10240;packet[29]=32'h800000;
            packet[30]=32'h1400000;packet[31]=5120;packet[32]=32'd3686400;
            packet[33]=32'h1800000;packet[34]=5120;packet[35]=32'd3686400;
            send();response(2,0);
        end
    endtask
    task frame;
        begin
            build(6,112,0,0);packet[16]=1;packet[17]=1;
            packet[19]=32'hffffffff;packet[20]=32'hffffffff;
            packet[21]=640;packet[22]=360;packet[23]=1280;packet[24]=720;packet[32]=2560;
            send();response(2,24);
            output_base=received[17];output_end=output_base+5120*720;
            if(!dut.u_backend.owned||received[20]!==1280*720)
                $fatal(1,"public frame handshake did not establish owned output");
        end
    endtask
    task read_and_compare(input [31:0] address,input integer count);
        reg [63:0] expected;
        begin
            build(4,0,address,count);send();response(2,count);
            for(integer word_index=0;word_index<count/8;word_index=word_index+1)begin
                expected=memory_value(address+word_index*8);
                checks=checks+1;
                if({received[17+word_index*2],received[16+word_index*2]}!==expected)
                    $fatal(1,"complete packet payload differs at word%0d",word_index);
            end
        end
    endtask
    task wait_prefetch;
        begin
            if(PREFETCH_ENABLE)begin
                while(!dut.u_backend.prefetch_valid&&!service_failed)tick(1);
                if(service_failed||!backend_idle||pending||rsp_valid)
                    $fatal(1,"prefetch did not complete cleanly");
            end
        end
    endtask
    reg [31:0] saved_reply[0:767];
    localparam [63:0] CONTROL=64'habcdef0000000400;
    integer i,j,n,mode=0,attempts,frame_offset;
    reg [63:0] destination;
    task header(input [31:0] status,input [31:0] bytes);
        begin
            c2h_addr=CONTROL;attempts=0;
            do begin
                native_read(2,1+(attempts%2));attempts=attempts+1;
                if(received[0]!=32'h36524d54)echo_check(16);
            end while(received[0]!=32'h36524d54&&attempts<2000);
            if(received[0]!==32'h36524d54||received[1]!==packet[1]||
                received[2]!==packet[2]||received[3]!==packet[3]||
                received[4]!==packet[4]||received[5]!==packet[5]||
                received[6]!==status||received[7]!==bytes||received[8]!==expected_offset)
                $fatal(1,"direct header identity/status mode%0d",mode);
            for(integer w=0;w<768;w=w+1)saved_reply[w]=w<16?received[w]:0;
        end
    endtask
    task check_crc;
        begin
            for(integer w=0;w<768;w=w+1)received[w]=saved_reply[w];
            checks=checks+1;if(received[14]!==packet_crc(1))$fatal(1,"direct whole-packet CRC");
        end
    endtask
    task raw_payload(input integer bytes,input [63:0] dest);
        integer left,piece,done_bytes,logical_word;
        reg [63:0] pointer;
        begin
            if(!dut.u_packet.u_mailbox.raw_held||dut.u_packet.u_mailbox.reply_write_ready)$fatal(1,"raw bank not held after header");
            left=bytes;done_bytes=0;pointer=dest;
            while(left>0)begin
                piece=left;if(piece>4096-pointer[11:0])piece=4096-pointer[11:0];
                c2h_addr=pointer;native_read(piece/32,1+(piece/32%32));
                for(integer w=0;w<piece/4;w=w+1)begin
                    logical_word=done_bytes/4+w;checks=checks+1;
                    if(received[w]!==((logical_word%2)==0?(expected_offset+(logical_word/2)*8)^32'h53a9c17d:(expected_offset+(logical_word/2)*8)^32'h9e3779b9))$fatal(1,"raw payload byte order word%0d",logical_word);
                    saved_reply[16+logical_word]=received[w];
                end
                left=left-piece;done_bytes=done_bytes+piece;pointer=pointer+piece;
                if(left>0)begin
                    if(!dut.u_packet.u_mailbox.raw_held||dut.u_packet.u_mailbox.raw_fence_pending||dut.u_packet.u_mailbox.reply_write_ready)
                        $fatal(1,"partial DATA freed bank or entered fence early");
                end else if(dut.u_packet.u_mailbox.raw_held||!dut.u_packet.u_mailbox.raw_fence_pending||dut.u_packet.u_mailbox.reply_write_ready)
                    $fatal(1,"payload freed bank before ordered fence");
            end
        end
    endtask
    task fence;
        begin
            c2h_addr=CONTROL;native_read(2,1);
            for(integer w=0;w<16;w=w+1)begin
                checks=checks+1;if(received[w]!==saved_reply[w])$fatal(1,"fence changed immutable header");
            end
            tick(12);
            if(dut.u_packet.u_mailbox.raw_request_pending||dut.u_packet.u_mailbox.raw_held||
                dut.u_packet.u_mailbox.raw_fence_pending||!dut.u_packet.u_mailbox.reply_write_ready||service_failed)
                $fatal(1,"fence did not retire cleanly");
        end
    endtask
    task raw_read(input [31:0] source,input integer count,input [63:0] dest);
        begin
            c2h_addr=CONTROL;build(9,0,source,count);send();header(2,count);
            raw_payload(count,dest);check_crc();
            if(mode==1)begin
                enable_p_clk=0;repeat(30)@(negedge sys_clk_p);
                if(!dut.u_packet.u_mailbox.raw_fence_pending||dut.u_packet.u_mailbox.reply_write_ready)
                    $fatal(1,"stopped PCIe clock freed direct bank before fence");
                enable_p_clk=1;
            end
            fence();
        end
    endtask
    task range_header(input [31:0] status,input [31:0] bytes);
        begin
            header(status,bytes);
            if(status==2)begin
                if(received[10]!==chunk_index||received[11]!==range_total||
                   received[12]!==range_start||received[13]!==chunk_count)
                    $fatal(1,"wrapper range chunk metadata");
            end else if(received[11]!==0||received[12]!==0||received[13]!==0)
                $fatal(1,"wrapper range error retained success metadata");
        end
    endtask
    task range_fence(input bit more);
        begin
            c2h_addr=CONTROL;native_read(2,1);
            for(integer w=0;w<16;w=w+1)
                if(received[w]!==saved_reply[w])$fatal(1,"wrapper range fence differs");
            tick(12);
            if(dut.u_packet.u_mailbox.raw_request_pending!==more||
               dut.u_packet.u_mailbox.raw_held||dut.u_packet.u_mailbox.raw_fence_pending||service_failed)
                $fatal(1,"wrapper range ownership after FENCE");
        end
    endtask
    localparam [31:0] FRAME_BYTES = 3686400;
    localparam [31:0] FIRST_OUTPUT_BASE = 32'h01800000;
    localparam [63:0] FRAME_ID = 64'h1234567800000001;
    integer arm_count = 0, header_count = 0, engine_jobs = 0, completion_count = 0;
    integer commands_before_release, wait_cycles;
    reg [511:0] captured_header = 0;
    reg stream_armed = 0, complete_stream = 0;

    // Model the stream consumer at the live-service interface. The native
    // stream fixture exercises data transfer and FENCE separately.
    assign stream_arm_ready = !stream_armed;
    assign stream_busy = stream_armed;
    assign stream_fault = 0;
    assign stream_done_valid = complete_stream;
    assign stream_done_error = 0;
    assign stream_done_bytes = FRAME_BYTES;

    always @(posedge sys_clk_p) begin
        if (!dut.u_packet.board_reset) begin
            if (dut.u_backend.history_job_valid && dut.u_backend.engine_cmd_ready &&
                dut.u_backend.frame_port)
                engine_jobs = engine_jobs + 1;
            if (stream_arm_valid && stream_arm_ready) begin
                if (stream_arm_addr !== FIRST_OUTPUT_BASE || stream_arm_bytes !== FRAME_BYTES ||
                    !dut.u_backend.owned || dut.u_backend.owned_id !== FRAME_ID)
                    $fatal(1, "STREAM_ARM lost frame extent or identity");
                arm_count = arm_count + 1;
                stream_armed <= 1;
            end
            if (stream_header_valid) begin
                if (!stream_armed) $fatal(1, "Header published before ARM");
                header_count = header_count + 1;
                captured_header = stream_header;
            end
            if (stream_done_valid && stream_done_ready) begin
                if (!stream_armed || header_count != 1)
                    $fatal(1, "Completion has no published stream");
                completion_count = completion_count + 1;
                stream_armed <= 0;
            end
            if (stream_armed && (!dut.u_backend.owned ||
                (dut.u_packet.cmd_valid && dut.u_packet.cmd_ready)))
                $fatal(1, "Backend admitted work or released its bank before stream drain");
        end
    end

    task request_exec(input [31:0] input_width, input [31:0] status);
        begin
            build(6, 112, 0, 0);
            packet[16] = 1;
            packet[17] = FRAME_ID[31:0];
            packet[18] = FRAME_ID[63:32];
            packet[19] = 32'hffffffff;
            packet[20] = 32'hffffffff;
            packet[21] = input_width;
            packet[22] = 360;
            packet[23] = 1280;
            packet[24] = 720;
            packet[32] = 2560;
            send();
            response(status, status == 2 ? 24 : 0);
        end
    endtask

    task build_release;
        begin
            build(7, 16, 0, 0);
            packet[16] = 1;
            packet[17] = 1;
            packet[18] = FRAME_ID[31:0];
            packet[19] = FRAME_ID[63:32];
        end
    endtask

    initial begin
        i = $value$plusargs("mode=%d", mode);
        tick(5); rst_n = 1; tick(5); p_reset = 0; tick(15);
        simple(1);
        if (received[10] !== 11) $fatal(1, "Full TAAU v6 OPEN capability differs");
        configure();
        if (mode == 0 || mode == 4 || mode == 5) begin
            request_exec(640, 2);
            if (engine_jobs != 1 || !dut.u_backend.owned || dut.u_backend.diag_lease ||
                dut.u_backend.owned_id !== FRAME_ID || received[16] !== 1 ||
                received[17] !== FIRST_OUTPUT_BASE || received[18] !== 5120 ||
                received[19] !== FRAME_BYTES || received[20] !== 1280*720 || received[21] !== 1)
                $fatal(1, "EXEC bank tuple differs jobs=%0d sequence=%0d base=%h stride=%0d bytes=%0d pixels=%0d bank=%0d",
                       engine_jobs, received[16], received[17], received[18], received[19], received[20], received[21]);
        end

        case (mode)
            0: begin
                build(12, 0, FIRST_OUTPUT_BASE, FRAME_BYTES);
                send(); response(2, 0);
                if (arm_count != 1 || header_count != 1 || !stream_armed ||
                    !dut.u_backend.stream_pending || !stream_done_ready ||
                    received[10] !== FRAME_BYTES || received[11] !== FIRST_OUTPUT_BASE ||
                    {received[13], received[12]} !== FRAME_ID)
                    $fatal(1, "Successful stream reply does not retain the EXEC lease");
                for (i = 0; i < 16; i = i + 1)
                    if (captured_header[32*i+:32] !== received[i])
                        $fatal(1, "Stream header differs from reply at word %0d", i);

                // A valid RELEASE can reach the packet front end while the
                // stream is pending. It must wait at the backend handshake.
                commands_before_release = backend_commands;
                build_release(); send();
                for (wait_cycles = 0; wait_cycles < 512 && !dut.u_packet.cmd_valid;
                     wait_cycles = wait_cycles + 1)
                    tick(1);
                tick(20);
                if (!dut.u_packet.cmd_valid || dut.u_packet.cmd_ready ||
                    backend_commands != commands_before_release || !dut.u_backend.owned ||
                    !dut.u_backend.stream_pending)
                    $fatal(1, "Early RELEASE did not wait for stream completion");

                complete_stream = 1;
                while (completion_count == 0) tick(1);
                complete_stream = 0;
                response(2, 0);
                if (completion_count != 1 || dut.u_backend.owned || dut.u_backend.history_busy ||
                    dut.u_backend.stream_pending || stream_armed ||
                    backend_commands != commands_before_release + 1)
                    $fatal(1, "Drained RELEASE failed to retire the frame bank");
                simple(2);
            end
            1: begin
                build(11, 16, 0, 0);
                packet[16] = 1;
                packet[17] = FRAME_ID[31:0];
                packet[18] = FRAME_ID[63:32];
                send(); response(3, 0);
            end
            2: begin
                build_release(); send(); response(3, 0);
            end
            3, 4, 5: begin
                build(12, 0, FIRST_OUTPUT_BASE + (mode == 4 ? 32 : 0),
                      FRAME_BYTES - (mode == 5 ? 32 : 0));
                send(); response(3, 0);
            end
            6: request_exec(639, 3);
            7: begin
                if (dut.u_backend.host_memory_burst.host_adapter.WIDE_WRITE_ENABLE != 1)
                    $fatal(1, "Full TAAU did not enable wide upload");
                build(3, 96, UPLOAD_BASE, 0);
                for (i = 0; i < 24; i = i + 1)
                    packet[16+i] = i % 2 == 0 ? (UPLOAD_BASE + (i/2)*8) ^ 32'h53a9c17d :
                                               (UPLOAD_BASE + (i/2)*8) ^ 32'h9e3779b9;
                send(); response(2, 0);
                if (received[10] !== 96 || burst_writes != 1)
                    $fatal(1, "Wide upload did not complete one write burst");
                read_and_compare(UPLOAD_BASE, 96);
                if (burst_reads != 1) $fatal(1, "Wide upload changed read path");
                simple(2);
            end
            default: $fatal(1, "Unknown full TAAU control mode");
        endcase

        if (mode != 0 && (arm_count || header_count || completion_count || stream_armed ||
            dut.u_packet.session_active || dut.u_backend.owned !== (mode == 4 || mode == 5)))
            $fatal(1, "Rejected operation escaped admission or changed the reserved bank");
        if (engine_jobs != ((mode == 0 || mode == 4 || mode == 5) ? 1 : 0) ||
            dut.u_backend.diag_lease || burst_descriptors != (mode == 7 ? 2 : 0) || service_failed)
            $fatal(1, "Unexpected engine, diagnostic lease, DDR access or fault");
        $display("READ_STREAM_CONTROL_PASS full_taau mode=%0d arms=%0d headers=%0d completions=%0d engine_jobs=%0d checks=%0d",
                 mode, arm_count, header_count, completion_count, engine_jobs, checks);
        $finish;
    end

    initial begin #100000000; $fatal(1, "Full TAAU stream control watchdog"); end
endmodule
