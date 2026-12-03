// One owned large read. DDR may stall while a bank fills. Native RC sees only
// complete, immutable <=1KiB chunks and its original staggered half-row data.
// Native drain permits bank reuse. Only the final ordered host fence establishes
// host visibility, which remains the KMD's responsibility.
module taau_dma_read_stream #(
    parameter [32:0] MEMORY_BYTES=33'd1073741824,
    parameter integer TIMEOUT_CYCLES=1000000,
    parameter integer MAX_STREAM_BYTES=3686400
)(
    input wire s_clk,p_clk,reset_async,s_cancel,
    input wire s_arm_valid,output wire s_arm_ready,
    input wire [31:0] s_arm_addr,s_arm_bytes,input wire [511:0] s_arm_header,
    output reg s_done_valid,input wire s_done_ready,
    output reg [3:0] s_done_error,output reg [31:0] s_done_bytes,
    output wire s_busy,output reg s_fault,
    output wire burst_desc_valid,input wire burst_desc_ready,output wire burst_desc_write,
    output wire [31:0] burst_desc_addr,burst_desc_bytes,output wire [15:0] burst_desc_tag,
    input wire burst_m_valid,output wire burst_m_ready,input wire [255:0] burst_m_data,
    input wire [31:0] burst_m_keep,input wire burst_m_last,
    input wire burst_status_valid,output wire burst_status_ready,
    input wire [3:0] burst_status_code,input wire [15:0] burst_status_tag,
    input wire [31:0] burst_status_bytes,
    input wire p_host_valid,input wire [63:0] p_host_addr,
    input wire [31:0] p_host_length_dw,input wire [7:0] p_host_tag,
    output wire p_host_take,
    output wire p_native_valid,output wire [63:0] p_native_addr,
    output wire [31:0] p_native_length_dw,output wire [7:0] p_native_tag,
    input wire p_run,p_link,p_c2h_enable,p_queue_full,p_queue_empty,p_idle,
    input wire p_ram_req_en,input wire [63:0] p_ram_req_addr,input wire [11:0] p_ram_req_len,
    output wire p_source_select,output wire [255:0] p_ram_reply_data,
    output wire p_busy,p_job_active,output reg p_fault
);
    localparam [3:0] E_INVALID=1,E_DDR=2,E_PROTOCOL=3,E_TIMEOUT=4,E_EPOCH=5;
    (* ASYNC_REG="TRUE" *) reg [1:0] s_release=3,p_release=3;
    always @(posedge s_clk or posedge reset_async)
        if(reset_async)s_release<=3;else s_release<={s_release[0],1'b0};
    always @(posedge p_clk or posedge reset_async)
        if(reset_async)p_release<=3;else p_release<={p_release[0],1'b0};
    wire s_reset=s_release[1],p_reset=p_release[1];

    reg arm_toggle,s_owned;
    reg [31:0] held_addr,held_bytes;
    reg [511:0] held_header;
    reg job_toggle,done_toggle;
    reg [3:0] p_error;
    reg [31:0] p_completed;
    reg completion_failure_pending,completion_success_pending,completion_notified;
    reg [3:0] observed_error;
    // Publish the completion tuple and its toggle on the same falling edge.
    // Both remain owned until the system-side completion is accepted. The
    // original two-stage toggle synchronizer therefore still gives the held
    // metadata a settling interval before its system-domain capture.
    (* syn_preserve=1 *) reg completion_published;
    (* syn_preserve=1 *) reg [3:0] completion_error;
    (* syn_preserve=1 *) reg [31:0] completion_bytes;
    (* syn_preserve=1 *) reg [1:0] release_published;
    reg [63:0] job_host;
    reg [7:0] job_tag;
    reg [1:0] bank_publish,bank_release;
    reg [10:0] bank_bytes[0:1];
    reg [31:0] payload_crc;
    (* ASYNC_REG="TRUE" *) reg arm_p1,arm_p2,job_s1,job_s2,done_s1,done_s2;
    (* ASYNC_REG="TRUE" *) reg [1:0] publish_p1,publish_p2,release_s1,release_s2;
    (* ASYNC_REG="TRUE" *) reg fault_p1,fault_p2;
    reg arm_seen,job_seen,done_seen;
    always @(posedge p_clk or posedge p_reset)begin
        if(p_reset)begin arm_p1<=0;arm_p2<=0;publish_p1<=0;publish_p2<=0;fault_p1<=0;fault_p2<=0;end
        else begin arm_p1<=arm_toggle;arm_p2<=arm_p1;publish_p1<=bank_publish;publish_p2<=publish_p1;
            fault_p1<=s_fault;fault_p2<=fault_p1;end
    end
    always @(posedge s_clk or posedge s_reset)begin
        if(s_reset)begin job_s1<=0;job_s2<=0;done_s1<=0;done_s2<=0;release_s1<=0;release_s2<=0;end
        else begin job_s1<=job_toggle;job_s2<=job_s1;done_s1<=completion_published;done_s2<=done_s1;
            release_s1<=release_published;release_s2<=release_s1;end
    end
    always @(negedge p_clk or posedge p_reset)begin
        if(p_reset)begin completion_published<=0;completion_error<=0;completion_bytes<=0;release_published<=0;end
        else begin completion_published<=done_toggle;completion_error<=p_error;completion_bytes<=p_completed;
            release_published<=bank_release;end
    end

    localparam [2:0] S_IDLE=0,S_BANK=1,S_DESC=2,S_READ=3,S_PUBLISH=4,S_WAIT=5;
    reg [2:0] s_state;
    reg s_bank,status_seen,read_complete;
    reg [31:0] read_position,read_address,s_watchdog;
    reg [11:0] s_host_page_offset;
    reg [10:0] read_bytes,received_bytes;
    reg [15:0] read_tag;
    reg [31:0] crc_state;
    reg done_pending;
    reg [3:0] done_error;
    reg [31:0] done_bytes;
    wire [31:0] crc_next;
    taau_bulk_crc256 payload_crc_step(.crc_in(crc_state),.data_in(burst_m_data),.crc_out(crc_next));
    wire data_fire=burst_m_valid&&burst_m_ready;
    wire status_fire=burst_status_valid&&burst_status_ready;
    wire data_bad=burst_m_keep!=32'hffffffff||burst_m_last!=(received_bytes+12'd32=={1'b0,read_bytes});
    wire status_bad=burst_status_code!=0||burst_status_tag!=read_tag||burst_status_bytes!={21'd0,read_bytes};
    wire s_unexpected=(burst_m_valid&&(s_state!=S_READ||read_complete))||
        (burst_status_valid&&(s_state!=S_READ||status_seen));
    wire s_progress=(burst_desc_valid&&burst_desc_ready)||data_fire||status_fire;
    wire s_timeout=s_state!=S_IDLE&&s_state!=S_WAIT&&!s_progress&&s_watchdog>=TIMEOUT_CYCLES-1;
    wire s_veto=(s_cancel&&s_owned)||s_unexpected||(data_fire&&data_bad)||(status_fire&&status_bad)||s_timeout;
    // The host tuple stays owned from job_toggle until done_toggle. Only its
    // page offset is needed by DDR, after the synchronized job notification.
    wire [11:0] next_host_page=s_host_page_offset+read_position[11:0];
    wire [12:0] page_left=13'd4096-{1'b0,next_host_page};
    wire [31:0] remaining=held_bytes-read_position;
    wire [10:0] bounded_bytes=remaining<1024?remaining[10:0]:11'd1024;
    wire [10:0] next_bytes=page_left<{2'd0,bounded_bytes}?page_left[10:0]:bounded_bytes;
    assign s_arm_ready=!s_reset&&!s_owned&&!s_done_valid&&!s_fault&&s_state==S_IDLE;
    assign s_busy=s_owned||s_done_valid||s_fault||s_state!=S_IDLE;
    assign burst_desc_valid=!s_reset&&!s_fault&&s_state==S_DESC;
    assign burst_desc_write=1'b0;
    assign burst_desc_addr=read_address;
    assign burst_desc_bytes={21'd0,read_bytes};
    assign burst_desc_tag=read_tag;
    // Accepted DDR work drains even after cancellation. Never recycle a bank
    // after a fault, and never reset this port independently of the DDR epoch.
    assign burst_m_ready=!s_reset&&s_state==S_READ&&!read_complete;
    assign burst_status_ready=!s_reset&&s_state==S_READ&&!status_seen;
    wire storage_write=data_fire&&!data_bad&&!s_fault;
    wire [8:0] storage_write_address={3'd0,s_bank,received_bytes[9:5]};
    task automatic s_fail(input [3:0] code);
        begin s_fault<=1;s_done_valid<=1;s_done_error<=code;s_done_bytes<=0;end
    endtask
    always @(posedge s_clk or posedge s_reset)begin
        if(s_reset)begin
            arm_toggle<=0;s_owned<=0;held_addr<=0;held_bytes<=0;held_header<=0;
            s_done_valid<=0;s_done_error<=0;s_done_bytes<=0;s_fault<=0;s_state<=S_IDLE;
            job_seen<=0;done_seen<=0;bank_publish<=0;bank_bytes[0]<=0;bank_bytes[1]<=0;
            s_bank<=0;read_position<=0;read_address<=0;read_bytes<=0;received_bytes<=0;
            read_tag<=0;status_seen<=0;read_complete<=0;crc_state<=32'hffffffff;payload_crc<=0;s_watchdog<=0;
            s_host_page_offset<=0;done_pending<=0;done_error<=0;done_bytes<=0;
        end else begin
            if(s_done_valid&&s_done_ready)begin s_done_valid<=0;if(!s_fault)s_owned<=0;end
            if(s_progress||s_state==S_IDLE||s_state==S_WAIT)s_watchdog<=0;
            else if(!s_fault)s_watchdog<=s_watchdog+1'b1;
            if(!s_fault)begin
                if(s_cancel&&s_owned)s_fail(E_EPOCH);
                else if(s_timeout)s_fail(E_TIMEOUT);
                else if(s_unexpected)s_fail(E_PROTOCOL);
                else if(data_fire&&data_bad)s_fail(E_DDR);
                else if(status_fire&&status_bad)s_fail(E_DDR);
                else if(done_pending&&done_error!=0)s_fail(done_error);
                else if(s_arm_valid&&s_arm_ready)begin
                    if(s_arm_addr[4:0]!=0||s_arm_bytes<=3072||s_arm_bytes>MAX_STREAM_BYTES||s_arm_bytes[4:0]!=0||
                        {1'b0,s_arm_addr}+{1'b0,s_arm_bytes}>MEMORY_BYTES)
                        s_fail(E_INVALID);
                    else begin held_addr<=s_arm_addr;held_bytes<=s_arm_bytes;held_header<=s_arm_header;
                        s_owned<=1;arm_toggle<=!arm_toggle;end
                end
            end
            if(done_s2!=done_seen)begin
                done_seen<=done_s2;
                done_error<=completion_error;done_bytes<=completion_bytes;done_pending<=1;
            end
            // Decode the held completion from local registers. A concurrent
            // cancel or DDR error keeps priority over a captured success.
            if(done_pending)begin
                done_pending<=0;
                if(!s_fault&&!s_veto&&done_error==0)begin
                    s_done_valid<=1;s_done_error<=0;s_done_bytes<=done_bytes;
                    s_state<=S_IDLE;
                end
            end
            if(data_fire)begin
                received_bytes<=received_bytes+11'd32;
                if(!data_bad&&!s_fault)begin crc_state<=crc_next;payload_crc<=~crc_next;end
                if(received_bytes+12'd32=={1'b0,read_bytes})read_complete<=1;
            end
            if(status_fire)status_seen<=1;
            if(!s_fault&&!s_veto)case(s_state)
                S_IDLE:if(job_s2!=job_seen&&!s_fault)begin
                    job_seen<=job_s2;s_host_page_offset<=job_host[11:0];
                    read_position<=0;s_bank<=0;crc_state<=32'hffffffff;s_state<=S_BANK;
                end
                S_BANK:if(!s_fault&&bank_publish[s_bank]==release_s2[s_bank])begin
                    read_address<=held_addr+read_position;read_bytes<=next_bytes;received_bytes<=0;
                    read_tag<=read_tag+1'b1;status_seen<=0;read_complete<=0;s_state<=S_DESC;
                end
                S_DESC:if(burst_desc_valid&&burst_desc_ready)s_state<=S_READ;
                S_READ:if((read_complete||(data_fire&&!data_bad&&burst_m_last))&&(status_seen||status_fire))begin
                    if(!s_fault&&!(data_fire&&data_bad)&&!(status_fire&&status_bad)&&!s_cancel)s_state<=S_PUBLISH;
                    else s_state<=S_WAIT;
                end
                S_PUBLISH:if(!s_fault&&!s_cancel)begin
                    bank_bytes[s_bank]<=read_bytes;bank_publish[s_bank]<=!bank_publish[s_bank];
                    read_position<=read_position+{21'd0,read_bytes};s_bank<=!s_bank;
                    s_state<=read_position+{21'd0,read_bytes}==held_bytes?S_WAIT:S_BANK;
                end
                default:begin end
            endcase
        end
    end

    localparam [3:0] P_OFF=0,P_ARMED=1,P_BANK=2,P_OFFER=3,P_ACTIVE=4,P_FENCE_WAIT=5,P_FENCE_PREP=6;
    reg [3:0] p_state;
    reg p_bank,fence_seen,operation_fence;
    reg [63:0] fence_host,operation_host,next_pull_address;
    reg [7:0] fence_tag,operation_tag;
    reg [10:0] operation_bytes;
    reg [31:0] sent_bytes,p_watchdog;
    reg [1:0] idle_samples;
    reg operation_active,source_served,pull_active;
    reg [5:0] pull_phase,pull_rows,pull_start,total_rows;
    reg low_valid,high_valid;
    reg [255:0] previous_row;
    reg [511:0] p_header;
    reg [31:0] p_frame_bytes,p_final_crc;
    reg [63:0] job_end;
    reg [1023:0] fence_packet;
    wire large_host=p_state==P_ARMED&&p_host_length_dw>768;
    assign p_host_take=p_host_valid&&!p_reset&&(p_fault||large_host||(p_state!=P_OFF&&p_state!=P_ARMED));
    wire [64:0] host_end={1'b0,p_host_addr}+{31'd0,p_host_length_dw,2'b0};
    // A fence occupies bytes 0x400..0x47f in one host page. Reject its
    // shape independently before comparing ranges, so no variable-length
    // addition feeds the fence overlap verdict. This page-local constant
    // end cannot wrap. The shape qualification also retains an unknown
    // verdict for an X/Z length or page offset in four-state simulation.
    wire fence_shape_bad=p_host_length_dw!=32||p_host_addr[4:0]!=0||p_host_addr[11:0]!=1024;
    wire [63:0] fence_end={p_host_addr[63:12],12'h480};
    wire fence_overlap=!fence_shape_bad&&p_host_addr<job_end&&fence_end>job_host;
    wire p_host_bad=p_host_take&&(p_state==P_ARMED ?
        (p_host_addr[4:0]!=0||p_host_length_dw!={2'd0,p_frame_bytes[31:2]}||host_end[64]||!p_run||!p_link||!p_c2h_enable||!p_idle||!p_queue_empty) :
        (fence_seen||fence_shape_bad||fence_overlap));
    wire p_epoch_bad=p_state!=P_OFF&&p_state!=P_ARMED&&(!p_run||!p_link||!p_c2h_enable);
    wire p_timeout_bad=p_state!=P_OFF&&p_state!=P_ARMED&&p_watchdog>=TIMEOUT_CYCLES-1;
    wire p_arm_bad=arm_p2!=arm_seen&&p_state!=P_OFF;
    wire p_pull_bad=p_ram_req_en&&operation_active&&
        (pull_active||p_ram_req_addr!=next_pull_address||p_ram_req_len<8||p_ram_req_len>256||
         p_ram_req_len[2:0]!=0||{1'b0,total_rows}+{1'b0,p_ram_req_len[8:3]}>{2'd0,operation_bytes[10:5]});
    // Any incoming host tuple gets its validation edge before publication.
    // This preserves the malformed-tuple veto while keeping its wide address
    // arithmetic out of the native RC valid and descriptor-data mux paths.
    assign p_native_valid=!p_reset&&!p_fault&&!fault_p2&&!p_host_valid&&p_state==P_OFFER&&p_run&&p_link&&p_c2h_enable&&!p_queue_full;
    assign p_native_addr=operation_host;
    assign p_native_length_dw={23'd0,operation_bytes[10:2]};
    assign p_native_tag=operation_tag;
    assign p_busy=p_state!=P_OFF||p_fault;
    assign p_job_active=(p_state!=P_OFF&&p_state!=P_ARMED)||p_fault;
    assign p_source_select=operation_active;
    wire [5:0] selected_row=pull_phase==0?pull_start:pull_start+pull_phase-6'd1;
    wire [8:0] row_read_address={3'd0,p_bank,selected_row[4:0]};
    wire row_read_enable=pull_active&&(pull_phase==0||(pull_phase>=2&&pull_phase<pull_rows+1));
    wire [255:0] memory_row;
    genvar lane;
    generate for(lane=0;lane<8;lane=lane+1)begin: bank_lane
        taau_native_sdpb32 storage(.write_clk(s_clk),.write_enable(storage_write),.write_address(storage_write_address),
            .write_data(burst_m_data[32*lane+:32]),.read_clk(p_clk),.read_enable(row_read_enable),
            .read_address(row_read_address),.read_data(memory_row[32*lane+:32]));
    end endgenerate
    reg [255:0] current_row;
    always @(posedge p_clk)if(row_read_enable&&operation_fence)current_row<=fence_packet[selected_row*256+:256];
    wire [255:0] selected_data=operation_fence?current_row:memory_row;
    // CPU little-endian row to exact native wire byte/DWORD ordering.
    function automatic [255:0] native_order(input [255:0] row);
        integer word_index,byte_index;
        begin for(word_index=0;word_index<8;word_index=word_index+1)
            for(byte_index=0;byte_index<4;byte_index=byte_index+1)
                native_order[255-word_index*32-byte_index*8-:8]=row[word_index*32+byte_index*8+:8];end
    endfunction
    wire [255:0] native_current=native_order(selected_data);
    reg [255:0] reply_data;
    always @*begin
        reply_data=0;
        if(low_valid)reply_data[127:0]=~native_current[255:128];
        if(high_valid)reply_data[255:128]=~previous_row[127:0];
    end
    assign p_ram_reply_data=reply_data;
    wire [511:0] summary_zero={384'd0,p_final_crc,p_frame_bytes,32'd0,32'h36534654};
    wire [31:0] summary_crc0,summary_crc1;
    reg [31:0] summary_crc_state;
    taau_bulk_crc256 summary_first(.crc_in(32'hffffffff),.data_in(summary_zero[255:0]),.crc_out(summary_crc0));
    taau_bulk_crc256 summary_second(.crc_in(summary_crc_state),.data_in(summary_zero[511:256]),.crc_out(summary_crc1));
    // These private staging registers are completely overwritten before a
    // fence descriptor can be offered. Keep their enables local to the two
    // preparation states. Raw host tuple validation still vetoes the state
    // transition and publication on the same edge, including a malformed
    // descriptor concurrent with either capture. A reset or fault can leave
    // arbitrary private bytes here; a later owner must prepare all bytes again.
    always @(posedge p_clk)begin
        if(p_state==P_OFF&&arm_p2!=arm_seen)begin
            p_header<=held_header;
            p_frame_bytes<=held_bytes;
        end
        // An armed legacy mailbox poll can leave a speculative tuple here.
        // The accepted large descriptor overwrites it on the same edge as
        // job_toggle. Only the independently validated control path can make
        // that tuple visible to DDR or the native descriptor producer.
        if(p_host_valid)begin
            if(p_state==P_ARMED)begin
                job_host<=p_host_addr;job_end<=host_end[63:0];job_tag<=p_host_tag;
            end else if(p_state!=P_OFF)begin
                fence_host<=p_host_addr;fence_tag<=p_host_tag;
            end
        end
        if(p_state==P_BANK&&publish_p2[p_bank]!=bank_release[p_bank])begin
            operation_fence<=0;operation_host<=job_host+{32'd0,sent_bytes};
            operation_bytes<=bank_bytes[p_bank];operation_tag<=job_tag;
        end else if(p_state==P_FENCE_PREP)begin
            operation_fence<=1;operation_host<=fence_host;
            operation_bytes<=128;operation_tag<=fence_tag;
        end
        if(p_state==P_FENCE_WAIT&&fence_seen)begin
            fence_packet<={summary_zero,p_header};
            summary_crc_state<=summary_crc0;
        end else if(p_state==P_FENCE_PREP)begin
            fence_packet[1023:992]<=~summary_crc1;
        end
    end
    // Error encoding samples independent causes before the event is published.
    // Protocol rejection is the default, so wide address/length validation is
    // absent from these private metadata enables. The control machine still
    // latches its sticky fault on the rejecting edge.
    always @(posedge p_clk)begin
        if(fault_p2)observed_error<=E_DDR;
        else if(p_epoch_bad)observed_error<=E_EPOCH;
        else if(p_timeout_bad)observed_error<=E_TIMEOUT;
        else observed_error<=E_PROTOCOL;
    end
    task automatic p_fail;
        begin if(!p_fault)begin
            p_fault<=1;
            if(!completion_notified)completion_failure_pending<=1;
            completion_success_pending<=0;
        end end
    endtask
    always @(posedge p_clk or posedge p_reset)begin
        if(p_reset)begin
            p_state<=P_OFF;arm_seen<=0;job_toggle<=0;done_toggle<=0;p_error<=0;p_completed<=0;p_fault<=0;
            completion_failure_pending<=0;completion_success_pending<=0;completion_notified<=0;
            p_bank<=0;fence_seen<=0;
            sent_bytes<=0;bank_release<=0;idle_samples<=0;operation_active<=0;source_served<=0;
            pull_active<=0;pull_phase<=0;pull_rows<=0;pull_start<=0;total_rows<=0;next_pull_address<=0;
            low_valid<=0;high_valid<=0;previous_row<=0;p_watchdog<=0;
            p_final_crc<=0;
        end else begin
            completion_failure_pending<=0;completion_success_pending<=0;
            // Notification follows the owned decision by one PCIe clock. A
            // fault reaching a queued success replaces it with one failure
            // event. Once published, this owner cannot toggle a second time.
            if(completion_failure_pending&&!completion_notified)begin
                p_error<=observed_error;p_completed<=0;done_toggle<=!done_toggle;
                completion_notified<=1;
            end else if(completion_success_pending&&!completion_notified&&!p_fault&&!fault_p2)begin
                p_error<=0;p_completed<=p_frame_bytes;done_toggle<=!done_toggle;
                completion_notified<=1;
            end
            if(low_valid)previous_row<=native_current;
            if(!pull_active||pull_phase==pull_rows+2)begin low_valid<=0;high_valid<=0;end
            else begin low_valid<=pull_phase>=1&&pull_phase<pull_rows+1;
                high_valid<=pull_phase>=2&&pull_phase<=pull_rows+1;end
            if(pull_active)begin
                if(pull_phase==pull_rows+2)begin pull_active<=0;if(total_rows==operation_bytes[10:5])source_served<=1;end
                else pull_phase<=pull_phase+1'b1;
            end
            if(p_state==P_OFF||p_state==P_ARMED||p_native_valid||p_ram_req_en||pull_active)p_watchdog<=0;
            else if(!p_fault)p_watchdog<=p_watchdog+1'b1;
            if(!p_fault)begin
                if(fault_p2)p_fail();
                else if(p_epoch_bad)p_fail();
                else if(p_timeout_bad)p_fail();
                else if(p_host_bad||p_arm_bad||p_pull_bad)p_fail();
                else begin
                    if(arm_p2!=arm_seen)begin
                        // The ARM toggle crosses only after the immutable
                        // tuple is held. All subsequent validation is local.
                        arm_seen<=arm_p2;p_final_crc<=0;p_state<=P_ARMED;completion_notified<=0;
                    end
                    if(p_host_take)begin
                        // p_host_bad already vetoed every malformed tuple on
                        // this same edge, including concurrent chunk publication.
                        if(p_state==P_ARMED)begin
                            job_toggle<=!job_toggle;
                            p_bank<=0;
                            sent_bytes<=0;
                            fence_seen<=0;
                            p_state<=P_BANK;
                        end else begin
                            fence_seen<=1;
                        end
                    end
                    if(p_ram_req_en&&operation_active)begin
                        pull_active<=1;pull_phase<=0;pull_rows<=p_ram_req_len[8:3];pull_start<=total_rows;
                        total_rows<=total_rows+p_ram_req_len[8:3];next_pull_address<=next_pull_address+{50'd0,p_ram_req_len,2'b0};
                    end
                    case(p_state)
                        P_BANK:if(publish_p2[p_bank]!=bank_release[p_bank])begin
                            p_state<=P_OFFER;
                        end
                        P_OFFER:if(p_native_valid)begin
                            operation_active<=1;source_served<=0;total_rows<=0;next_pull_address<=operation_host;
                            idle_samples<=0;p_state<=P_ACTIVE;
                        end
                        P_ACTIVE:begin
                            // These are raw native signals. The wrapper's virtual
                            // job BUSY must not feed back into this drain proof.
                            if(source_served&&!pull_active&&p_idle&&p_queue_empty&&!p_ram_req_en)begin
                                if(idle_samples==1)begin
                                    operation_active<=0;idle_samples<=0;
                                    if(operation_fence)begin completion_success_pending<=1;p_state<=P_OFF;end
                                    else begin bank_release[p_bank]<=publish_p2[p_bank];p_bank<=!p_bank;
                                        sent_bytes<=sent_bytes+{21'd0,operation_bytes};
                                        if(sent_bytes+{21'd0,operation_bytes}==p_frame_bytes)begin
                                            // Final DDR status and bank publication
                                            // precede this native drain acknowledgement.
                                            p_final_crc<=payload_crc;p_state<=P_FENCE_WAIT;
                                        end else p_state<=P_BANK;
                                    end
                                end else idle_samples<=idle_samples+1'b1;
                            end else idle_samples<=0;
                        end
                        P_FENCE_WAIT:if(fence_seen)begin
                            p_state<=P_FENCE_PREP;
                        end
                        P_FENCE_PREP:begin
                            p_state<=P_OFFER;end
                        default:begin end
                    endcase
                end
            end
        end
    end
endmodule
