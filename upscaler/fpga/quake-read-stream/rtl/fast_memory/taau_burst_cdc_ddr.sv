// Small streaming queues, not a frame store. reset_async MUST also reset the
// DDR controller: its untagged APP interface cannot cancel an outstanding read.
// PCIe/PERST must not drive this epoch reset. Faults quarantine this epoch; an
// error completion is not evidence that DDR is drained or safe to reset alone.
// Gray pointers, held RAM data and reset release require physical CDC review.
module taau_burst_cdc_ddr #(
    parameter logic [32:0] MEMORY_BYTES=33'h040000000,
    parameter integer MAX_DESC_BYTES=65536,
    parameter integer FIFO_DEPTH=4,
    parameter integer FAST_MEMORY_FALLING_CDC=0,
    parameter integer TIMEOUT_CYCLES=1000000
)(
    input wire reset_async,input wire s_clk,input wire m_clk,
    input wire desc_valid,output wire desc_ready,input wire desc_write,
    input wire [31:0] desc_addr,desc_bytes,input wire [15:0] desc_tag,
    input wire s_valid,output wire s_ready,input wire [255:0] s_data,
    input wire [31:0] s_keep,input wire s_last,
    output wire m_valid,input wire m_ready,output wire [255:0] m_data,
    output wire [31:0] m_keep,output wire m_last,
    output reg status_valid,input wire status_ready,output reg [3:0] status_code,
    output reg [15:0] status_tag,output reg [31:0] status_bytes,
    input wire m_calib_complete,input wire m_memory_fault,
    output wire s_reset,m_reset,s_online,m_online,s_calib_complete,
    output wire s_fault,m_fault,s_busy,m_busy,
    output wire [28:0] app_addr,output wire [2:0] app_cmd,
    output wire app_en,input wire app_rdy,output wire app_burst,
    output wire [255:0] app_wdf_data,output wire [31:0] app_wdf_mask,
    output wire app_wdf_wren,app_wdf_end,input wire app_wdf_rdy,
    input wire [255:0] app_rd_data,input wire app_rd_data_valid,app_rd_data_end
);
    (* ASYNC_REG="TRUE",syn_preserve=1 *) reg [1:0] s_release=3,m_release=3;
    always @(posedge s_clk or posedge reset_async)
        if(reset_async)s_release<=3;else s_release<={s_release[0],1'b0};
    always @(posedge m_clk or posedge reset_async)
        if(reset_async)m_release<=3;else m_release<={m_release[0],1'b0};
    assign s_reset=s_release[1];assign m_reset=m_release[1];
    wire dq_so,dq_mo,wq_so,wq_mo,rq_so,rq_mo,cq_so,cq_mo;
    wire dq_ready,dq_valid,wq_ready,wq_valid,rq_ready,rq_valid,cq_ready,cq_valid;
    wire [80:0] dq_data;
    wire [288:0] wq_data,rq_data;
    wire [51:0] cq_data;
    reg source_active,source_write,source_queued,source_failed,memory_active,memory_failed;
    reg [15:0] source_tag,memory_tag;
    reg [31:0] source_length,write_remaining,read_delivered,memory_length;
    reg [3:0] fault_wait;
    (* ASYNC_REG="TRUE",syn_preserve=1 *) reg fault_s1,fault_s2,calib_s1,calib_s2;
    wire core_fault,core_busy;
    wire memory_fault_crossing,memory_calib_crossing;
    assign m_fault=memory_failed||core_fault||m_memory_fault;
    assign s_fault=source_failed||fault_s2;
    assign s_online=!s_reset&&dq_so&&wq_so&&rq_mo&&cq_mo;
    assign m_online=!m_reset&&dq_mo&&wq_mo&&rq_so&&cq_so;
    assign s_calib_complete=calib_s2;
    assign s_busy=source_active||status_valid||s_fault;
    assign m_busy=memory_active||core_busy||dq_valid||m_fault;
    generate if(FAST_MEMORY_FALLING_CDC)begin: gen_falling_status
        (* syn_preserve=1 *) reg fault_published,calib_published;
        always @(negedge m_clk or posedge m_reset)
            if(m_reset)begin fault_published<=0;calib_published<=0;end
            else begin
                fault_published<=m_fault;
                calib_published<=m_calib_complete;
            end
        assign memory_fault_crossing=fault_published;
        assign memory_calib_crossing=calib_published;
    end else begin: gen_direct_status
        assign memory_fault_crossing=!m_reset&&m_fault;
        assign memory_calib_crossing=!m_reset&&m_calib_complete;
    end endgenerate
    always @(posedge s_clk or posedge s_reset)
        if(s_reset)begin fault_s1<=0;fault_s2<=0;calib_s1<=0;calib_s2<=0;end
        else begin
            fault_s1<=memory_fault_crossing;fault_s2<=fault_s1;
            calib_s1<=memory_calib_crossing;calib_s2<=calib_s1;
        end
    // Accept one private claim before validating its frozen tuple. READY never
    // depends on live descriptor arithmetic or on the descriptor queue's space.
    localparam [2:0] SOURCE_EMPTY=0,SOURCE_SUM=1,SOURCE_ROUND=2,SOURCE_CHECK=3,SOURCE_QUEUE=4;
    reg [2:0] source_prepare_state;
    reg [80:0] source_descriptor;
    reg [32:0] descriptor_end,descriptor_burst_end;
    reg descriptor_good;
    assign desc_ready=s_online&&s_calib_complete&&!s_fault&&!source_active&&!status_valid&&!rq_valid&&!cq_valid;
    wire descriptor_fire=desc_valid&&desc_ready;
    wire source_reject=source_active&&!status_valid&&source_prepare_state==SOURCE_QUEUE&&!descriptor_good;
    wire source_orphan=s_online&&(cq_valid||rq_valid)&&(!source_active||!source_queued);
    wire source_pending_protocol_fault=source_active&&!status_valid&&source_prepare_state==SOURCE_QUEUE&&
        descriptor_good&&(source_failed||source_orphan);
    wire source_descriptor_valid=s_online&&source_active&&!source_queued&&!status_valid&&!s_fault&&
        source_prepare_state==SOURCE_QUEUE&&descriptor_good&&!rq_valid&&!cq_valid;
    wire source_descriptor_fire=source_descriptor_valid&&dq_ready;
    wire completion_fire=status_valid&&status_ready;
    // As with the APP preparation below, only the control state needs reset.
    // These stages consume the same captured address, length, operation and tag.
    always @(posedge s_clk)begin
        if(descriptor_fire)source_descriptor<={desc_write,desc_addr,desc_bytes,desc_tag};
        descriptor_end<={1'b0,source_descriptor[79:48]}+{1'b0,source_descriptor[47:16]};
        descriptor_burst_end<=(descriptor_end+33'd31)&33'h1ffffffe0;
        descriptor_good<=source_descriptor[52:48]==0&&source_descriptor[47:16]!=0&&
            source_descriptor[47:16]<=MAX_DESC_BYTES&&descriptor_burst_end<=MEMORY_BYTES&&
            descriptor_end<=33'h080000000;
    end
    always @(posedge s_clk or posedge s_reset)begin
        if(s_reset)source_prepare_state<=SOURCE_EMPTY;
        else if(completion_fire)source_prepare_state<=SOURCE_EMPTY;
        else case(source_prepare_state)
            SOURCE_EMPTY:if(descriptor_fire)source_prepare_state<=SOURCE_SUM;
            SOURCE_SUM:source_prepare_state<=SOURCE_ROUND;
            SOURCE_ROUND:source_prepare_state<=SOURCE_CHECK;
            SOURCE_CHECK:source_prepare_state<=SOURCE_QUEUE;
            SOURCE_QUEUE:if(source_reject||source_pending_protocol_fault||source_descriptor_fire)
                source_prepare_state<=SOURCE_EMPTY;
            default:source_prepare_state<=SOURCE_EMPTY;
        endcase
    end
    assign s_ready=s_online&&source_active&&source_queued&&source_write&&!status_valid&&!s_fault&&write_remaining!=0&&wq_ready;
    wire write_fire=s_valid&&s_ready;
    wire [5:0] write_span=write_remaining>=32?6'd32:write_remaining[5:0];
    wire [31:0] write_mask=32'hffffffff>>(32-write_span);
    // A fault never withdraws already queued read data or a held completion.
    assign m_valid=s_online&&source_active&&source_queued&&!source_write&&rq_valid;
    assign {m_last,m_keep,m_data}=rq_data;
    wire read_fire=m_valid&&m_ready;
    wire [31:0] read_remaining=source_length-read_delivered;
    wire [5:0] read_span=read_remaining>=32?6'd32:read_remaining[5:0];
    wire [31:0] read_mask=32'hffffffff>>(32-read_span);
    wire [3:0] completion_code=cq_data[51:48];
    wire [15:0] completion_tag=cq_data[47:32];
    wire [31:0] completion_bytes=cq_data[31:0];
    wire completion_matches=completion_tag==source_tag&&completion_bytes<=source_length&&
        (completion_code!=0||completion_bytes==source_length);
    wire completion_drained=source_write||read_delivered==completion_bytes;
    wire completion_take=s_online&&source_active&&source_queued&&!status_valid&&cq_valid&&
        (!completion_matches||(completion_drained&&!rq_valid));
    // If a stopped/faulted APP domain cannot return its tagged result, publish
    // a failure for the current source claim after synchronizer/queue settling.
    // This does not release memory ownership: sticky fault forbids a new claim.
    wire failed_without_completion=source_active&&!status_valid&&fault_s2&&
        fault_wait==15&&!cq_valid&&!rq_valid;
    always @(posedge s_clk or posedge s_reset)begin
        if(s_reset)begin
            source_active<=0;source_write<=0;source_queued<=0;source_failed<=0;source_tag<=0;
            source_length<=0;write_remaining<=0;read_delivered<=0;fault_wait<=0;
            status_valid<=0;status_code<=0;status_tag<=0;status_bytes<=0;
        end else begin
            if(completion_fire)begin status_valid<=0;source_active<=0;source_queued<=0;end
            if(fault_s2&&source_active)begin if(fault_wait!=15)fault_wait<=fault_wait+1'b1;end
            else fault_wait<=0;
            if(descriptor_fire)begin
                source_active<=1;source_write<=desc_write;source_queued<=0;source_tag<=desc_tag;
                source_length<=desc_bytes;write_remaining<=desc_bytes;read_delivered<=0;
            end
            if(source_descriptor_fire)source_queued<=1;
            if(write_fire)begin
                write_remaining<=write_remaining-write_span;
                if(s_last!=(write_remaining<=32)||(s_keep&~write_mask)!=0)source_failed<=1;
            end
            if(read_fire)begin
                read_delivered<=read_delivered+read_span;
                if(read_remaining==0||m_last!=(read_remaining<=32)||m_keep!=read_mask)source_failed<=1;
            end
            if(source_reject)begin
                status_valid<=1;status_tag<=source_tag;status_bytes<=0;
                status_code<=source_descriptor[52:48]!=0?4'd1:source_descriptor[47:16]==0?4'd3:4'd2;
            end else if(source_pending_protocol_fault)begin
                status_valid<=1;status_tag<=source_tag;status_bytes<=0;status_code<=4'd7;
            end else if(completion_take)begin
                status_valid<=1;status_tag<=source_tag;
                status_code<=completion_matches?completion_code:4'd7;
                status_bytes<=completion_matches?completion_bytes:read_delivered;
                if(!completion_matches)source_failed<=1;
            end else if(failed_without_completion)begin
                status_valid<=1;status_tag<=source_tag;status_code<=4'd6;
                status_bytes<=source_write?0:read_delivered;source_failed<=1;
            end
            if(source_orphan)source_failed<=1;
        end
    end
    wire core_desc_ready,core_s_ready,core_m_valid,core_status_valid;
    wire [255:0] core_m_data;
    wire [31:0] core_m_keep,core_status_bytes;
    wire core_m_last;
    wire [3:0] core_status_code;
    wire [15:0] core_status_tag;
    // Keep the FIFO head until the core accepts it. Snapshot the complete tuple
    // before checking its range, so the verdict, core inputs and ownership
    // bookkeeping always refer to the same descriptor. In particular, retain
    // the APP-domain range check even though the source also validates ranges.
    localparam [2:0] PREP_EMPTY=0,PREP_SUM=1,PREP_ROUND=2,PREP_CHECK=3,PREP_READY=4;
    reg [2:0] prepare_state;
    reg [80:0] prepared_descriptor;
    reg [32:0] prepared_end,prepared_burst_end;
    reg prepared_range_error;
    wire prepare_eligible=m_online&&!memory_active&&!m_fault&&dq_valid;
    wire core_desc_valid=prepare_eligible&&prepare_state==PREP_READY;
    wire core_desc_fire=core_desc_valid&&core_desc_ready;
    wire core_status_take=core_status_valid&&memory_active&&cq_ready;
    // Private data registers need no reset: only PREP_READY publishes them,
    // after all three arithmetic stages have consumed the frozen tuple. The
    // local capture enable keeps online/fault fanout off these wide FF CEs.
    always @(posedge m_clk)begin
        if(prepare_state==PREP_EMPTY)prepared_descriptor<=dq_data;
        prepared_end<={1'b0,prepared_descriptor[79:48]}+{1'b0,prepared_descriptor[47:16]};
        prepared_burst_end<=(prepared_end+33'd31)&33'h1ffffffe0;
        prepared_range_error<=prepared_burst_end>MEMORY_BYTES||prepared_end>33'h080000000;
    end
    always @(posedge m_clk or posedge m_reset)begin
        if(m_reset)prepare_state<=PREP_EMPTY;
        else if(!prepare_eligible||core_desc_fire)prepare_state<=PREP_EMPTY;
        else case(prepare_state)
            PREP_EMPTY:prepare_state<=PREP_SUM;
            PREP_SUM:prepare_state<=PREP_ROUND;
            PREP_ROUND:prepare_state<=PREP_CHECK;
            PREP_CHECK:prepare_state<=PREP_READY;
            PREP_READY:prepare_state<=PREP_READY;
            default:prepare_state<=PREP_EMPTY;
        endcase
    end
    always @(posedge m_clk or posedge m_reset)begin
        if(m_reset)begin memory_active<=0;memory_failed<=0;memory_tag<=0;memory_length<=0;end
        else begin
            if(m_memory_fault)memory_failed<=1;
            if(core_desc_fire)begin memory_active<=1;memory_tag<=prepared_descriptor[15:0];memory_length<=prepared_descriptor[47:16];end
            if(core_status_take)begin
                memory_active<=0;
                if(core_status_tag!=memory_tag||core_status_bytes>memory_length||
                   (core_status_code==0&&core_status_bytes!=memory_length))memory_failed<=1;
            end
            if(m_online&&core_status_valid&&!memory_active)memory_failed<=1;
        end
    end
    // Default four shallow queues contain only 2578 storage bits. Explicit FF
    // storage avoids the 46 logical /92 converted BSRAM observed in the first
    // fast-v2 build; existing pointer, peek and accepted-event logic is unchanged.
    // The opt-in board50/APP100 integration reuses the word bridge's physical
    // phase boundaries and owned-head contract on every queue. The generic
    // burst fabric retains its original rising-edge implementation by default.
    taau_async_fifo #(.WIDTH(81),.DEPTH(2),.SYNC_PEEK_HEAD(1),
        .OWNED_HEAD_STAGE(FAST_MEMORY_FALLING_CDC),
        .DEST_CDC_FALLING_EDGE(FAST_MEMORY_FALLING_CDC),
        .SHARED_DOMAIN_RESETS(1),.FF_STORAGE(1)) descriptors(
        .reset_async(reset_async),.s_clk(s_clk),.s_valid(source_descriptor_valid),.s_ready(dq_ready),
        .s_data(source_descriptor),.s_online(dq_so),
        .m_clk(m_clk),.m_valid(dq_valid),.m_ready(core_desc_fire),.m_data(dq_data),.m_online(dq_mo),
        .s_domain_reset(s_reset),.m_domain_reset(m_reset));
    // This private head is consumed only with wq_valid and core_s_ready. Keep
    // all core KEEP/LAST validation, but avoid feeding empty/online masking of
    // 289 invalid payload bits back through that validation into its wide CE.
    // Reset still zeroes the FIFO output; other queues retain their default mask.
    taau_async_fifo #(.WIDTH(289),.DEPTH(FIFO_DEPTH),.SYNC_PEEK_HEAD(1),
        .OWNED_HEAD_STAGE(FAST_MEMORY_FALLING_CDC),
        .DEST_CDC_FALLING_EDGE(FAST_MEMORY_FALLING_CDC),
        .SHARED_DOMAIN_RESETS(1),.FF_STORAGE(1),.MASK_INVALID_OUTPUT(0)) writes(
        .reset_async(reset_async),.s_clk(s_clk),.s_valid(write_fire),.s_ready(wq_ready),
        .s_data({s_last,s_keep,s_data}),.s_online(wq_so),
        .m_clk(m_clk),.m_valid(wq_valid),.m_ready(core_s_ready&&memory_active&&!m_fault),.m_data(wq_data),.m_online(wq_mo),
        .s_domain_reset(s_reset),.m_domain_reset(m_reset));
    taau_async_fifo #(.WIDTH(289),.DEPTH(FIFO_DEPTH),.SYNC_PEEK_HEAD(1),
        .OWNED_HEAD_STAGE(FAST_MEMORY_FALLING_CDC),
        .SOURCE_CDC_FALLING_EDGE(FAST_MEMORY_FALLING_CDC),
        .PREFETCH_FREE_SLOT(FAST_MEMORY_FALLING_CDC),
        .SHARED_DOMAIN_RESETS(1),.FF_STORAGE(1)) reads(
        .reset_async(reset_async),.s_clk(m_clk),.s_valid(core_m_valid&&memory_active),.s_ready(rq_ready),
        .s_data({core_m_last,core_m_keep,core_m_data}),.s_online(rq_so),
        .m_clk(s_clk),.m_valid(rq_valid),.m_ready(read_fire),.m_data(rq_data),.m_online(rq_mo),
        .s_domain_reset(m_reset),.m_domain_reset(s_reset));
    taau_async_fifo #(.WIDTH(52),.DEPTH(2),.SYNC_PEEK_HEAD(1),
        .OWNED_HEAD_STAGE(FAST_MEMORY_FALLING_CDC),
        .SOURCE_CDC_FALLING_EDGE(FAST_MEMORY_FALLING_CDC),
        .PREFETCH_FREE_SLOT(FAST_MEMORY_FALLING_CDC),
        .SHARED_DOMAIN_RESETS(1),.FF_STORAGE(1)) completions(
        .reset_async(reset_async),.s_clk(m_clk),.s_valid(core_status_valid&&memory_active),.s_ready(cq_ready),
        .s_data({core_status_code,core_status_tag,core_status_bytes}),.s_online(cq_so),
        .m_clk(s_clk),.m_valid(cq_valid),.m_ready(completion_take),.m_data(cq_data),.m_online(cq_mo),
        .s_domain_reset(m_reset),.m_domain_reset(s_reset));
    // Supply the exact original 33-bit range predicate from the registered
    // preparation stages, rather than rebuilding its sum/round/compare cone
    // between the reset-masked FIFO head and the core's descriptor acceptance.
    // Standalone frame_dma_ddr users keep their default live range validation.
    frame_dma_ddr #(.MEMORY_BYTES(MEMORY_BYTES),.TIMEOUT_CYCLES(TIMEOUT_CYCLES),
                    .PREVALIDATED_DESCRIPTOR_RANGE(1)) memory(
        .clk(m_clk),.rst(m_reset),.init_calib_complete(m_calib_complete&&!m_memory_fault),
        .desc_valid(core_desc_valid),.desc_ready(core_desc_ready),.desc_write(prepared_descriptor[80]),
        .desc_addr(prepared_descriptor[79:48]),.desc_bytes(prepared_descriptor[47:16]),.desc_tag(prepared_descriptor[15:0]),
        .desc_range_error(prepared_range_error),
        .s_valid(wq_valid&&memory_active),.s_ready(core_s_ready),.s_data(wq_data[255:0]),
        .s_keep(wq_data[287:256]),.s_last(wq_data[288]),
        .m_valid(core_m_valid),.m_ready(rq_ready&&memory_active),.m_data(core_m_data),.m_keep(core_m_keep),.m_last(core_m_last),
        .status_valid(core_status_valid),.status_ready(memory_active?cq_ready:1'b1),
        .status_code(core_status_code),.status_tag(core_status_tag),.status_bytes(core_status_bytes),
        .fault(core_fault),.busy(core_busy),
        .app_addr(app_addr),.app_cmd(app_cmd),.app_en(app_en),.app_rdy(app_rdy),.app_burst(app_burst),
        .app_wdf_data(app_wdf_data),.app_wdf_mask(app_wdf_mask),.app_wdf_wren(app_wdf_wren),
        .app_wdf_end(app_wdf_end),.app_wdf_rdy(app_wdf_rdy),.app_rd_data(app_rd_data),
        .app_rd_data_valid(app_rd_data_valid),.app_rd_data_end(app_rd_data_end));
`ifndef SYNTHESIS
    initial begin
        if(MAX_DESC_BYTES<32||MAX_DESC_BYTES>65536||FIFO_DEPTH<2||(FIFO_DEPTH&(FIFO_DEPTH-1))!=0)
            $fatal(1,"Invalid bounded burst queue parameters");
    end
`endif
endmodule
