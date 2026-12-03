// Native-RAM mailbox semantic service, board clock domain. Functional v3 uses
// the existing live client's explicit spatial/reset descriptors; unsupported
// temporal/depth/motion descriptors are rejected, never silently substituted.
// Opt-in Tang row-stream derivative; v3 wire with unchanged history ownership.
// Bank strides require32-byte alignment only in this separate variant.
module taau_read_batch_frame_service #(
    parameter [32:0] MEMORY_BYTES=33'd1073741824,
    parameter integer TIMEOUT_CYCLES=1000000,
    parameter integer READ_CACHE_ENABLE=1,
    // Legacy integration parameters remain accepted. The private reply
    // prefetch below is independently selected and never changes READ ranges.
    parameter integer BRAM_CACHE_WORDS=1024,
    parameter integer REPLY_PREFETCH_ENABLE=1,
    parameter integer ENGINE_BURST_ENABLE=0,
    parameter integer HOST_BURST_ENABLE=0,
    parameter integer READ_RANGE_ENABLE=0,
    parameter integer READ_STREAM_ENABLE=0,
    // Separate memory-only diagnostic image. Production frame admission stays
    // selected by the default zero and retains its EXEC/output-lease contract.
    parameter integer MEMORY_PROBE_ENABLE=0,
    // Separate passive profiling image. Ordinary rendering instantiates no bank.
    parameter integer PERF_ENABLE=1,
    parameter integer DIRECT_OUTPUT_ENABLE=0,
    parameter integer HOST_WIDE_WRITE_ENABLE=0
)(
    input wire clk,rst,transport_reset,
    input wire reply_commit,
    input wire memory_ready,memory_fault,memory_busy,
    input wire cmd_valid,output wire cmd_ready,
    input wire [15:0] cmd_opcode,
    input wire [13:0] cmd_payload_bytes,
    input wire [31:0] cmd_ddr_offset,cmd_flags,cmd_arg0,cmd_arg1,cmd_arg2,cmd_arg3,
    output wire [9:0] payload_read_addr,input wire [31:0] payload_read_data,
    output reg reply_we,output reg [9:0] reply_addr,output reg [31:0] reply_wdata,
    output reg done_valid,input wire done_ready,
    output reg [31:0] done_error,output reg [13:0] done_payload_bytes,
    output reg [31:0] done_arg0,done_arg1,done_arg2,done_arg3,
    output wire mem_req_valid,input wire mem_req_ready,output wire mem_req_write,
    output wire [31:0] mem_req_addr,output wire [63:0] mem_req_wdata,
    output wire [7:0] mem_req_wstrb,
    input wire mem_rsp_valid,output wire mem_rsp_ready,
    input wire [63:0] mem_rsp_rdata,input wire mem_rsp_error,
    output wire burst_desc_valid,input wire burst_desc_ready,output wire burst_desc_write,
    output wire [31:0] burst_desc_addr,burst_desc_bytes,output wire [15:0] burst_desc_tag,
    output wire burst_s_valid,input wire burst_s_ready,output wire [255:0] burst_s_data,
    output wire [31:0] burst_s_keep,output wire burst_s_last,
    input wire burst_m_valid,output wire burst_m_ready,input wire [255:0] burst_m_data,
    input wire [31:0] burst_m_keep,input wire burst_m_last,
    input wire burst_status_valid,output wire burst_status_ready,input wire [3:0] burst_status_code,
    input wire [15:0] burst_status_tag,input wire [31:0] burst_status_bytes,
    output wire stream_arm_valid,input wire stream_arm_ready,
    output wire [31:0] stream_arm_addr,stream_arm_bytes,
    input wire stream_done_valid,output wire stream_done_ready,
    input wire [3:0] stream_done_error,input wire [31:0] stream_done_bytes,
    input wire stream_busy,stream_fault,
    output wire backend_idle,
    output reg failed,
    input wire [255:0] payload_read_row
);
    localparam [15:0] OPEN=1,CLOSE=2,WRITE=3,READ=4,CONFIG=5,EXEC=6,RELEASE=7,PROFILE=8,RAW_READ=9,READ_RANGE=10,DIAG_LEASE=11,READ_STREAM=12;
    localparam [32:0] PROBE_BASE=33'h004000000,PROBE_DATA_BASE=33'h004000040,
        PROBE_DATA_END=33'h004384040,PROBE_END=33'h004384080;
    localparam [5:0] IDLE=0,ADMIT=1,LOAD_ADDR=2,LOAD_CAPTURE=3,DECODE=4,
        CONFIG_CHECK=5,CONFIG_OVERLAP=6,WRITE_CHECK=7,WORD_LOW_ADDR=8,
        WORD_LOW_CAPTURE=9,WORD_HIGH_ADDR=10,WORD_HIGH_CAPTURE=11,
        WORD_REQUEST=12,WORD_RESPONSE=13,READ_REPLY_LOW=14,READ_REPLY_HIGH=15,
        EXEC_CHECK=16,EXEC_BANK=17,FRAME_SUBMIT=18,FRAME_RUN=19,FRAME_REPLY=20,
        RELEASE_PULSE=21,RESET_WAIT=22,COMPLETE=23,CANCEL_DRAIN=24,TERMINAL=25,EXEC_BANK_CHECK=26,
        PROFILE_REPLY=27,PREFETCH_REQUEST=28,PREFETCH_RESPONSE=29,
        PREFETCH_COMPLETE=31,CACHE_PRIME=32,CACHE_CAPTURE=33,HOST_START=34,HOST_RUN=35,STREAM_ARM=36;
    localparam [31:0] BAD_COMMAND=1,BAD_SESSION=2,MEMORY_ERROR=3,MEMORY_TIMEOUT=4,FRAME_ERROR=5;
    reg [5:0] state;
    reg [15:0] op;
    reg [13:0] length,byte_index,transfer_bytes;
    reg [31:0] address,arg0,flags,args_other;
    reg [7:0] load_index,load_words;
    // At most28 command words, all captured before EXEC publication. WRITE
    // streams two words directly from the front-end RAM, with no payload copy.
    reg [31:0] words[0:27];
    reg [31:0] bank_base[0:5],bank_stride[0:5],bank_capacity[0:5];
    reg [2:0] bank_index,other_index;
    reg [63:0] checked_end,color_end,bank_product;
    reg session,configured,owned,cancel_pending,soft_reset;
    reg [63:0] owned_id;
    reg [31:0] frame_sequence;
    // EXEC already checks each stride*height product before frame submission.
    // Retain the output extents there instead of adding a multiplier to READ.
    reg [32:0] checked_output_bytes[0:1];
    reg [31:0] owned_output_base;
    reg [32:0] owned_output_end;
    reg diag_lease;
    reg stream_pending;
    reg [63:0] diag_last_lease_id;
    reg prefetch_pending,prefetch_valid,read_from_prefetch;
    reg [31:0] prefetch_address,prefetch_sequence;
    reg [13:0] prefetch_bytes,prefetch_index;
    reg [63:0] prefetch_frame_id;
    reg prefetch_output_bank;
    reg [5:0] reply_index;
    reg [63:0] word_value;
    reg [31:0] ticks;
    wire context_rst=rst||soft_reset;
    wire canceled=cancel_pending||transport_reset;
    wire frame_port=!MEMORY_PROBE_ENABLE&&state==FRAME_RUN;
    wire host_port=state==HOST_START||state==HOST_RUN;
    wire host_bus=HOST_BURST_ENABLE&&host_port;
    wire orphan_response=mem_rsp_valid&&(!frame_port||ENGINE_BURST_ENABLE)&&state!=WORD_RESPONSE&&state!=PREFETCH_RESPONSE&&
        !((state==WORD_REQUEST||state==PREFETCH_REQUEST)&&mem_req_ready);

    wire history_frame_ready,history_job_valid,history_job_history,history_read_bank,history_write_bank;
    wire history_done_ready,history_completion_valid,history_release_ready,history_busy,history_stale;
    wire [63:0] history_job_id,history_completion_id;
    wire [1:0] history_completion_status;
    wire engine_cmd_ready,engine_done_valid,engine_fault,engine_busy;
    wire [63:0] engine_done_id;
    wire [3:0] engine_done_error;
    wire [31:0] engine_pixels,engine_req_addr;
    wire engine_req_valid,engine_req_write,engine_rsp_ready;
    wire engine_req_ready,engine_rsp_valid,engine_rsp_error;
    wire [63:0] engine_rsp_rdata;
    wire adapter_busy,adapter_fault,word_adapter_busy,word_adapter_fault;
    wire h_cmd_ready,h_done_valid,h_fault,h_busy,h_reply_we;
    wire [3:0] h_done_error;
    wire [31:0] h_done_bytes,h_reply_wdata;
    wire [9:0] h_payload_read_addr,h_reply_addr;
    wire h_desc_valid,h_desc_write,h_s_valid,h_s_last,h_m_ready,h_status_ready;
    wire [31:0] h_desc_addr,h_desc_bytes,h_s_keep;
    wire [15:0] h_desc_tag;
    wire [255:0] h_s_data;
    reg burst_active,burst_write;
    reg [31:0] burst_write_remaining;
    wire burst_descriptor_fire=burst_desc_valid&&burst_desc_ready;
    wire burst_write_fire=burst_s_valid&&burst_s_ready;
    wire burst_status_fire=burst_status_valid&&burst_status_ready;
    wire [5:0] burst_write_span=burst_write_remaining>=32?6'd32:burst_write_remaining[5:0];
    assign adapter_busy=(ENGINE_BURST_ENABLE?burst_active:word_adapter_busy)||(HOST_BURST_ENABLE&&h_busy);
    assign adapter_fault=(ENGINE_BURST_ENABLE?1'b0:word_adapter_fault)||(HOST_BURST_ENABLE&&h_fault);
    // This is only a local ownership witness. The arbiter and DDR CDC retain
    // their claim and sticky fault until the common memory epoch is reset.
    // PCIe transport cancellation waits for the whole frame to drain below.
    always @(posedge clk)begin
        if(context_rst)begin burst_active<=0;burst_write<=0;burst_write_remaining<=0;end
        else if(ENGINE_BURST_ENABLE)begin
            if(burst_descriptor_fire)begin
                burst_active<=1;burst_write<=burst_desc_write;
                burst_write_remaining<=burst_desc_bytes;
            end
            if(burst_write_fire)burst_write_remaining<=burst_write_remaining-burst_write_span;
            if(burst_status_fire)burst_active<=0;
        end
    end
    wire backend_memory_busy=memory_busy||adapter_busy;
    wire backend_memory_fault=memory_fault||adapter_fault||(READ_STREAM_ENABLE&&stream_fault);
    assign backend_idle=state==IDLE&&!done_valid&&!engine_busy&&!backend_memory_busy&&
        (!READ_STREAM_ENABLE||(!stream_pending&&!stream_busy));
    assign stream_arm_valid=READ_STREAM_ENABLE&&state==STREAM_ARM&&!rst&&!canceled&&!failed;
    assign stream_arm_addr=address;
    assign stream_arm_bytes=arg0;
    assign stream_done_ready=READ_STREAM_ENABLE&&stream_pending&&!rst;
    wire frame_submit=!MEMORY_PROBE_ENABLE&&state==FRAME_SUBMIT&&!canceled&&!adapter_busy;
    wire e_desc_valid,e_desc_ready,e_desc_write,e_s_valid,e_s_ready,e_s_last;
    wire e_m_valid,e_m_ready,e_m_last,e_status_valid,e_status_ready;
    wire [31:0] e_desc_addr,e_desc_bytes,e_s_keep,e_m_keep,e_status_bytes;
    wire [15:0] e_desc_tag,e_status_tag;
    wire [255:0] e_s_data,e_m_data;
    wire [3:0] e_status_code;
    wire [63:0] engine_req_wdata;
    wire [7:0] engine_req_wstrb;
    wire [2:0] write_history_index=3'd2+{2'd0,history_write_bank};
    wire [2:0] read_history_index=3'd2+{2'd0,history_read_bank};
    wire [2:0] output_index=3'd4+{2'd0,history_write_bank};
    wire [63:0] input_color_end={32'd0,words[15]}+{32'd0,words[16]}*{32'd0,words[6]};
    wire [32:0] read_end={1'b0,address}+{19'd0,transfer_bytes};
    wire [32:0] command_transfer_end={1'b0,address}+{19'd0,(op==WRITE?length:arg0[13:0])};
    wire probe_features=MEMORY_PROBE_ENABLE&&DIRECT_OUTPUT_ENABLE&&HOST_BURST_ENABLE&&
        ENGINE_BURST_ENABLE&&READ_RANGE_ENABLE;
    wire probe_transfer_in_window=PROBE_END<=MEMORY_BYTES&&{1'b0,address}>=PROBE_BASE&&
        command_transfer_end<=PROBE_END;
    wire probe_lease_metadata_valid=words[0]==32'd1&&words[3]==32'd0&&
        {words[2],words[1]}!=64'd0&&{words[2],words[1]}>diag_last_lease_id;
    wire probe_release_metadata_valid=words[0]==32'd1&&words[1]==frame_sequence&&
        {words[3],words[2]}==owned_id;
    wire [32:0] prefetch_remaining=owned_output_end-read_end;
    wire [13:0] next_prefetch_bytes=prefetch_remaining>=33'd3008 ?
        14'd3008 : prefetch_remaining[13:0];
    wire prefetch_epoch=owned&&prefetch_frame_id==owned_id&&
        prefetch_sequence==frame_sequence&&prefetch_output_bank==history_write_bank;
    wire prefetch_start=REPLY_PREFETCH_ENABLE&&!HOST_BURST_ENABLE&&reply_commit&&prefetch_pending&&prefetch_epoch;
    wire prefetch_hit=REPLY_PREFETCH_ENABLE&&!HOST_BURST_ENABLE&&prefetch_valid&&prefetch_epoch&&
        (cmd_opcode==READ||(DIRECT_OUTPUT_ENABLE&&cmd_opcode==RAW_READ))&&cmd_ddr_offset==prefetch_address&&cmd_arg0=={18'd0,prefetch_bytes};
    wire prefetch_port=state==PREFETCH_REQUEST||state==PREFETCH_RESPONSE;
    wire [63:0] prefetch_word;
    wire prefetch_we=REPLY_PREFETCH_ENABLE&&state==PREFETCH_RESPONSE&&
        mem_rsp_valid&&mem_rsp_ready&&!mem_rsp_error&&!canceled;
    wire cache_next=state==READ_REPLY_LOW&&read_from_prefetch&&byte_index+8<transfer_bytes;
    wire [8:0] cache_read_address=byte_index[11:3]+{8'd0,cache_next};
    generate if(REPLY_PREFETCH_ENABLE&&!HOST_BURST_ENABLE)begin: reply_prefetch
        // One unpublished payload, 376x64 bits, in two existing SDPB wrappers.
        // Validity follows the last write edge. Neither RAM is reset or exposed
        // to the packet frontend until a validated matching READ copies it.
        taau_native_sdpb32 low_words(
            .write_clk(clk),.write_enable(prefetch_we),.write_address(prefetch_index[11:3]),
            .write_data(mem_rsp_rdata[31:0]),.read_clk(clk),.read_enable(state==CACHE_PRIME||cache_next),
            .read_address(cache_read_address),.read_data(prefetch_word[31:0])
        );
        taau_native_sdpb32 high_words(
            .write_clk(clk),.write_enable(prefetch_we),.write_address(prefetch_index[11:3]),
            .write_data(mem_rsp_rdata[63:32]),.read_clk(clk),.read_enable(state==CACHE_PRIME||cache_next),
            .read_address(cache_read_address),.read_data(prefetch_word[63:32])
        );
    end else begin: no_reply_prefetch
        assign prefetch_word=64'd0;
    end endgenerate
    // Profile v1 keeps 64-bit word units. Each accepted stream beat contributes
    // the number of touched eight-byte lanes, rather than four unconditionally.
    function automatic [2:0] touched_words(input [31:0] keep);
        begin
            touched_words={2'd0,|keep[7:0]}+{2'd0,|keep[15:8]}+
                {2'd0,|keep[23:16]}+{2'd0,|keep[31:24]};
        end
    endfunction
    wire stream_stall=(e_desc_valid&&!e_desc_ready)||(e_s_valid&&!e_s_ready);
    wire stream_wait=burst_active&&(!burst_write?!e_m_valid&&!e_status_valid:
        burst_write_remaining==0&&!e_status_valid);
    wire [2:0] stream_read_words=e_m_valid&&e_m_ready?touched_words(e_m_keep):3'd0;
    wire [2:0] stream_write_words=e_s_valid&&e_s_ready?touched_words(e_s_keep):3'd0;
    wire perf_complete;
    wire [31:0] perf_word;
    generate if(PERF_ENABLE)begin:performance
    taau_perf_counters #(.STREAM_MEMORY(ENGINE_BURST_ENABLE)) counters(
        .clk(clk),.rst(context_rst),
        .frame_start(frame_submit&&history_frame_ready),
        .engine_start(history_job_valid&&engine_cmd_ready&&frame_port&&!adapter_busy),
        .engine_done(engine_done_valid&&history_done_ready&&frame_port),
        .frame_done(frame_port&&history_completion_valid&&!canceled&&
            history_completion_status==0&&history_completion_id=={words[2],words[1]}),
        .frame_error(backend_memory_fault||engine_fault||history_stale||orphan_response||
            (frame_port&&history_completion_valid&&
             (history_completion_status!=0||history_completion_id!={words[2],words[1]}))),
        .cancel(canceled),.frame_id({words[2],words[1]}),.frame_sequence(frame_sequence+32'd1),
        .engine_req_valid(engine_req_valid&&frame_port),.engine_req_ready(engine_req_ready),
        .engine_req_write(engine_req_write),.engine_rsp_valid(engine_rsp_valid),.engine_rsp_ready(engine_rsp_ready),
        .backend_req_valid(mem_req_valid&&frame_port),.backend_req_ready(mem_req_ready),
        .backend_req_write(mem_req_write),.backend_rsp_valid(mem_rsp_valid&&frame_port),
        .backend_rsp_ready(mem_rsp_ready&&frame_port),.cache_clear_busy(1'b0),
        .stream_stall(stream_stall),.stream_wait(stream_wait),
        .stream_read_words(stream_read_words),.stream_write_words(stream_write_words),
        .read_index(reply_index[4:0]),.read_data(perf_word),.complete(perf_complete)
    );
    end else begin:no_performance
        assign perf_word=32'd0;
        assign perf_complete=1'b0;
    end endgenerate
    // The public native-v1 scaler has one geometry. Check all 32 descriptor
    // bits before truncating dimensions at the engine/history interfaces.
    // Strides and allocation capacities remain explicit in the unchanged ABI.
    wire exec_basic=words[0]==32'd1 &&
        words[5]==32'd640 && words[6]==32'd360 &&
        words[7]==32'd1280 && words[8]==32'd720 &&
        words[3]==32'hffffffff && words[4]==32'hffffffff &&
        words[9]==0 && words[10]==0 && words[11]==0 && words[12]==0 && words[13]==0 && words[14]==0 &&
        words[17]==0 && words[18]==0 && words[19]==0 && words[20]==0 &&
        words[21]==0 && words[22]==0 && words[23]==0 && words[24]==0 && words[25]==0 && words[26]==0 && words[27]==0 &&
        words[15][4:0]==0 && words[16][4:0]==0 && words[16]>=words[5]*4 && input_color_end<={31'd0,MEMORY_BYTES};
    assign cmd_ready=!rst&&!soft_reset&&!transport_reset&&!cancel_pending&&!failed&&
        !backend_memory_fault&&memory_ready&&state==IDLE&&!adapter_busy&&!prefetch_start&&
        (!READ_STREAM_ENABLE||!stream_pending);
    assign payload_read_addr=host_bus?h_payload_read_addr:
        state==WORD_LOW_ADDR||state==WORD_LOW_CAPTURE ? byte_index[11:2] :
        state==WORD_HIGH_ADDR||state==WORD_HIGH_CAPTURE ? byte_index[11:2]+10'd1 : load_index;
    assign mem_req_valid=!rst&&!failed&&!memory_fault&&(frame_port?engine_req_valid:
        state==WORD_REQUEST||state==PREFETCH_REQUEST);
    assign mem_req_write=frame_port?engine_req_write:!prefetch_port&&op==WRITE;
    assign mem_req_addr=frame_port?engine_req_addr:prefetch_port?
        prefetch_address+{18'd0,prefetch_index}:address+{18'd0,byte_index};
    assign mem_req_wdata=frame_port?engine_req_wdata:word_value;
    assign mem_req_wstrb=frame_port?engine_req_wstrb:8'hff;
    assign mem_rsp_ready=!rst&&!failed&&!memory_fault&&(frame_port?engine_rsp_ready:
        state==WORD_RESPONSE||state==PREFETCH_RESPONSE);

    taau_history_control history(
        .clk(clk),.rst(context_rst),.frame_valid(frame_submit),.frame_ready(history_frame_ready),
        .frame_id({words[2],words[1]}),.previous_frame_id({words[4],words[3]}),
        .input_width(14'd640),.input_height(14'd360),.output_width(14'd1280),.output_height(14'd720),
        .jitter_x(words[9]),.jitter_y(words[10]),.previous_jitter_x(words[11]),.previous_jitter_y(words[12]),
        .temporal(1'b0),.reset_history(1'b1),.depth_valid(1'b0),.motion_valid(1'b0),.static_scene(1'b0),
        .job_valid(history_job_valid),.job_ready(engine_cmd_ready&&frame_port&&!adapter_busy),.job_id(history_job_id),
        .job_history_valid(history_job_history),.job_read_bank(history_read_bank),.job_write_bank(history_write_bank),
        .engine_done(engine_done_valid&&frame_port),.engine_done_ready(history_done_ready),
        .engine_done_id(engine_done_id),.engine_error(engine_done_error!=0),
        .completion_valid(history_completion_valid),.completion_ready(frame_port),.completion_status(history_completion_status),
        .completion_id(history_completion_id),.release_valid(!MEMORY_PROBE_ENABLE&&state==RELEASE_PULSE&&!canceled),
        .release_ready(history_release_ready),.release_id(owned_id),.busy(history_busy),.stale_done(history_stale)
    );
    // Row buffers use the existing exact integer bilinear Tang extension.
    // The selected transport changes only the engine's memory interface.
    taau_spatial_stream_engine #(.MEMORY_BYTES(MEMORY_BYTES),.TIMEOUT_CYCLES(TIMEOUT_CYCLES),
        .MAX_INPUT_WIDTH(640)) engine(
        .clk(clk),.rst(context_rst),.memory_fault(backend_memory_fault),
        .cmd_valid(history_job_valid&&frame_port&&!adapter_busy),.cmd_ready(engine_cmd_ready),.cmd_id(history_job_id),
        .cmd_input_width(14'd640),.cmd_input_height(14'd360),
        .cmd_output_width(14'd1280),.cmd_output_height(14'd720),
        .cmd_color_base(words[15]),.cmd_color_stride(words[16]),
        .cmd_history_base(bank_base[write_history_index]),.cmd_history_stride(bank_stride[write_history_index]),
        .cmd_output_base(bank_base[output_index]),.cmd_output_stride(bank_stride[output_index]),
        .desc_valid(e_desc_valid),.desc_ready(e_desc_ready),.desc_write(e_desc_write),
        .desc_addr(e_desc_addr),.desc_bytes(e_desc_bytes),.desc_tag(e_desc_tag),
        .s_valid(e_s_valid),.s_ready(e_s_ready),.s_data(e_s_data),.s_keep(e_s_keep),.s_last(e_s_last),
        .m_valid(e_m_valid),.m_ready(e_m_ready),.m_data(e_m_data),.m_keep(e_m_keep),.m_last(e_m_last),
        .status_valid(e_status_valid),.status_ready(e_status_ready),.status_code(e_status_code),
        .status_tag(e_status_tag),.status_bytes(e_status_bytes),
        .done_valid(engine_done_valid),.done_ready(history_done_ready&&frame_port),.done_id(engine_done_id),
        .done_error(engine_done_error),.done_pixels(engine_pixels),.fault(engine_fault),.busy(engine_busy)
    );
    wire word_desc_ready,word_s_ready,word_m_valid,word_m_last,word_status_valid;
    wire [255:0] word_m_data;
    wire [31:0] word_m_keep,word_status_bytes;
    wire [15:0] word_status_tag;
    wire [3:0] word_status_code;
    assign burst_desc_valid=ENGINE_BURST_ENABLE&&!context_rst&&(host_bus?h_desc_valid:frame_port&&e_desc_valid);
    assign burst_desc_write=host_bus?h_desc_write:e_desc_write;
    assign burst_desc_addr=host_bus?h_desc_addr:e_desc_addr;
    assign burst_desc_bytes=host_bus?h_desc_bytes:e_desc_bytes;
    assign burst_desc_tag=host_bus?h_desc_tag:e_desc_tag;
    assign burst_s_valid=ENGINE_BURST_ENABLE&&!context_rst&&(host_bus?h_s_valid:e_s_valid);
    assign burst_s_data=host_bus?h_s_data:e_s_data;
    assign burst_s_keep=host_bus?h_s_keep:e_s_keep;
    assign burst_s_last=host_bus?h_s_last:e_s_last;
    assign burst_m_ready=ENGINE_BURST_ENABLE&&!context_rst&&(host_bus?h_m_ready:e_m_ready);
    assign burst_status_ready=ENGINE_BURST_ENABLE&&!context_rst&&(host_bus?h_status_ready:e_status_ready);
    assign e_desc_ready=ENGINE_BURST_ENABLE?(!HOST_BURST_ENABLE||frame_port)&&burst_desc_ready:word_desc_ready;
    assign e_s_ready=ENGINE_BURST_ENABLE?(!HOST_BURST_ENABLE||frame_port)&&burst_s_ready:word_s_ready;
    assign e_m_valid=ENGINE_BURST_ENABLE?(!HOST_BURST_ENABLE||frame_port)&&burst_m_valid:word_m_valid;
    assign e_m_data=ENGINE_BURST_ENABLE?burst_m_data:word_m_data;
    assign e_m_keep=ENGINE_BURST_ENABLE?burst_m_keep:word_m_keep;
    assign e_m_last=ENGINE_BURST_ENABLE?burst_m_last:word_m_last;
    assign e_status_valid=ENGINE_BURST_ENABLE?(!HOST_BURST_ENABLE||frame_port)&&burst_status_valid:word_status_valid;
    assign e_status_code=ENGINE_BURST_ENABLE?burst_status_code:word_status_code;
    assign e_status_tag=ENGINE_BURST_ENABLE?burst_status_tag:word_status_tag;
    assign e_status_bytes=ENGINE_BURST_ENABLE?burst_status_bytes:word_status_bytes;
    // Mailbox spans use the same reserved burst port as FRAME_RUN. The
    // legacy scalar payload is packed/unpacked locally. The wide write
    // path takes complete rows from the same synchronous request RAM.
    // Either path needs one DDR descriptor for the validated span.
    // Legacy word prefetch is absent in this variant. Every READ uses an
    // exact validated burst, including requests outside the output lease.
    generate if(HOST_BURST_ENABLE)begin: host_memory_burst
        taau_mailbox_burst_adapter #(
            .MEMORY_BYTES(MEMORY_BYTES), .TIMEOUT_CYCLES(TIMEOUT_CYCLES),
            .WIDE_WRITE_ENABLE(HOST_WIDE_WRITE_ENABLE)
        ) host_adapter(
            .clk(clk),.rst(context_rst),.memory_fault(memory_fault),.cancel(canceled),
            .cmd_valid(state==HOST_START&&!canceled&&!failed),.cmd_ready(h_cmd_ready),
            .cmd_write(op==WRITE),.cmd_addr(address),.cmd_bytes(transfer_bytes),
            .payload_read_addr(h_payload_read_addr),.payload_read_data(payload_read_data),
            .payload_read_row(payload_read_row),
            .reply_we(h_reply_we),.reply_addr(h_reply_addr),.reply_wdata(h_reply_wdata),
            .done_valid(h_done_valid),.done_ready(state==HOST_RUN),.done_error(h_done_error),
            .done_bytes(h_done_bytes),.fault(h_fault),.busy(h_busy),
            .desc_valid(h_desc_valid),.desc_ready(host_bus&&burst_desc_ready),.desc_write(h_desc_write),
            .desc_addr(h_desc_addr),.desc_bytes(h_desc_bytes),.desc_tag(h_desc_tag),
            .s_valid(h_s_valid),.s_ready(host_bus&&burst_s_ready),.s_data(h_s_data),.s_keep(h_s_keep),.s_last(h_s_last),
            .m_valid(host_bus&&burst_m_valid),.m_ready(h_m_ready),.m_data(burst_m_data),.m_keep(burst_m_keep),.m_last(burst_m_last),
            .status_valid(host_bus&&burst_status_valid),.status_ready(h_status_ready),
            .status_code(burst_status_code),.status_tag(burst_status_tag),.status_bytes(burst_status_bytes)
        );
    end else begin: legacy_host_memory
        assign h_cmd_ready=1'b0;assign h_done_valid=1'b0;assign h_fault=1'b0;assign h_busy=1'b0;
        assign h_done_error=4'd0;assign h_done_bytes=32'd0;
        assign h_reply_we=1'b0;assign h_reply_addr=10'd0;assign h_reply_wdata=32'd0;
        assign h_payload_read_addr=10'd0;
        assign h_desc_valid=1'b0;assign h_desc_write=1'b0;assign h_desc_addr=32'd0;assign h_desc_bytes=32'd0;
        assign h_desc_tag=16'd0;assign h_s_valid=1'b0;assign h_s_data=256'd0;assign h_s_keep=32'd0;
        assign h_s_last=1'b0;assign h_m_ready=1'b0;assign h_status_ready=1'b0;
    end endgenerate
    // One descriptor and one accepted word at a time. Error status does not
    // authorize epoch/buffer reuse: adapter faults poison this parent service.
    taau_burst_to_word #(.MEMORY_BYTES(MEMORY_BYTES),.TIMEOUT_CYCLES(TIMEOUT_CYCLES)) word_adapter(
        .clk(clk),.rst(context_rst),.memory_fault(memory_fault),
        .desc_valid(e_desc_valid&&frame_port&&!ENGINE_BURST_ENABLE),.desc_ready(word_desc_ready),.desc_write(e_desc_write),
        .desc_addr(e_desc_addr),.desc_bytes(e_desc_bytes),.desc_tag(e_desc_tag),
        .s_valid(e_s_valid&&!ENGINE_BURST_ENABLE),.s_ready(word_s_ready),.s_data(e_s_data),.s_keep(e_s_keep),.s_last(e_s_last),
        .m_valid(word_m_valid),.m_ready(e_m_ready&&!ENGINE_BURST_ENABLE),.m_data(word_m_data),.m_keep(word_m_keep),.m_last(word_m_last),
        .status_valid(word_status_valid),.status_ready(e_status_ready&&!ENGINE_BURST_ENABLE),.status_code(word_status_code),
        .status_tag(word_status_tag),.status_bytes(word_status_bytes),.fault(word_adapter_fault),.busy(word_adapter_busy),
        .mem_req_valid(engine_req_valid),.mem_req_ready(engine_req_ready),.mem_req_write(engine_req_write),
        .mem_req_addr(engine_req_addr),.mem_req_wdata(engine_req_wdata),.mem_req_wstrb(engine_req_wstrb),
        .mem_rsp_valid(engine_rsp_valid),.mem_rsp_ready(engine_rsp_ready),
        .mem_rsp_rdata(engine_rsp_rdata),.mem_rsp_error(engine_rsp_error)
    );
    assign engine_req_ready=frame_port&&mem_req_ready;
    assign engine_rsp_valid=frame_port&&mem_rsp_valid;
    assign engine_rsp_rdata=mem_rsp_rdata;
    assign engine_rsp_error=mem_rsp_error;
    task automatic finish(input [31:0] code);
        begin done_error<=code;done_valid<=1;state<=COMPLETE;end
    endtask
    task automatic hard_failure(input [31:0] code);
        begin
            failed<=1;done_error<=code;done_valid<=1;state<=TERMINAL;
            prefetch_pending<=0;prefetch_valid<=0;read_from_prefetch<=0;
        end
    endtask
    always @(posedge clk)begin
        if(rst)begin
            state<=IDLE;session<=0;configured<=0;owned<=0;cancel_pending<=0;soft_reset<=0;failed<=0;
            done_valid<=0;done_error<=0;done_payload_bytes<=0;done_arg0<=0;done_arg1<=0;done_arg2<=0;done_arg3<=0;
            reply_we<=0;reply_addr<=0;reply_wdata<=0;op<=0;length<=0;address<=0;arg0<=0;flags<=0;args_other<=0;
            load_index<=0;load_words<=0;bank_index<=0;other_index<=0;byte_index<=0;transfer_bytes<=0;ticks<=0;
            owned_id<=0;frame_sequence<=0;reply_index<=0;word_value<=0;checked_end<=0;color_end<=0;bank_product<=0;
            checked_output_bytes[0]<=0;checked_output_bytes[1]<=0;owned_output_base<=0;owned_output_end<=0;
            diag_lease<=0;diag_last_lease_id<=0;stream_pending<=0;
            prefetch_pending<=0;prefetch_valid<=0;read_from_prefetch<=0;prefetch_address<=0;
            prefetch_bytes<=0;prefetch_index<=0;prefetch_sequence<=0;prefetch_frame_id<=0;prefetch_output_bank<=0;
        end else begin
            soft_reset<=0;reply_we<=0;
            if(READ_STREAM_ENABLE&&stream_done_valid&&stream_done_ready)stream_pending<=0;
            if(HOST_BURST_ENABLE&&state==HOST_RUN&&!canceled)begin
                reply_we<=h_reply_we;reply_addr<=h_reply_addr;reply_wdata<=h_reply_wdata;
            end
            if(transport_reset)cancel_pending<=1;
            if(canceled)begin prefetch_pending<=0;prefetch_valid<=0;read_from_prefetch<=0;end
            if(!failed&&HOST_BURST_ENABLE&&h_fault)
                hard_failure(h_done_error == 4'd3 ? MEMORY_TIMEOUT : MEMORY_ERROR);
            else if(!failed&&(backend_memory_fault||engine_fault||history_stale||orphan_response||
                (READ_STREAM_ENABLE&&stream_done_valid&&
                 (!stream_pending||stream_done_error!=0||stream_done_bytes!=arg0))))hard_failure(MEMORY_ERROR);
            else if(!failed)begin
                if(canceled&&state!=FRAME_RUN&&state!=WORD_REQUEST&&state!=WORD_RESPONSE&&
                   state!=PREFETCH_REQUEST&&state!=PREFETCH_RESPONSE&&state!=HOST_RUN&&
                   state!=CANCEL_DRAIN&&state!=TERMINAL)
                    begin done_valid<=0;state<=CANCEL_DRAIN;end
                else case(state)
                    IDLE: if(prefetch_start)begin
                        // Publication starts background DDR work only after the
                        // preceding packet payload and CRC have become immutable.
                        prefetch_pending<=0;prefetch_valid<=0;prefetch_index<=0;ticks<=0;
                        state<=PREFETCH_REQUEST;
                    end else if(cmd_valid&&cmd_ready)begin
                        read_from_prefetch<=prefetch_hit;
                        prefetch_pending<=0;prefetch_valid<=0;
                        op<=cmd_opcode;length<=cmd_payload_bytes;address<=cmd_ddr_offset;arg0<=cmd_arg0;
                        flags<=cmd_flags;args_other<=cmd_arg1|cmd_arg2|cmd_arg3;
                        done_valid<=0;done_error<=0;done_payload_bytes<=0;done_arg0<=0;done_arg1<=0;done_arg2<=0;done_arg3<=0;
                        load_index<=0;byte_index<=0;state<=ADMIT;
                    end
                    ADMIT:begin
                        if(flags||args_other||(op!=READ&&op!=RAW_READ&&op!=READ_RANGE&&op!=READ_STREAM&&arg0!=0)||
                           (op!=READ&&op!=RAW_READ&&op!=READ_RANGE&&op!=READ_STREAM&&op!=WRITE&&address!=0)||
                           (op!=OPEN&&!session))finish(BAD_COMMAND);
                        else case(op)
                            OPEN,CLOSE:if(length!=0||owned||engine_busy||history_busy||backend_memory_busy)finish(BAD_SESSION);
                                else begin
                                    session<=op==OPEN;configured<=0;owned<=0;frame_sequence<=0;
                                    diag_lease<=0;diag_last_lease_id<=0;soft_reset<=1;state<=RESET_WAIT;
                                end
                            CONFIG:if(configured||length!=80)finish(BAD_COMMAND);
                                else begin load_words<=20;state<=LOAD_ADDR;end
                            EXEC:if(MEMORY_PROBE_ENABLE||!configured||owned||length!=112||frame_sequence==32'hffffffff)finish(BAD_COMMAND);
                                else begin load_words<=28;state<=LOAD_ADDR;end
                            RELEASE:if(!configured||!owned||length!=16)finish(BAD_COMMAND);
                                else begin load_words<=4;state<=LOAD_ADDR;end
                            PROFILE:if(MEMORY_PROBE_ENABLE||!PERF_ENABLE||!configured||!owned||length!=0||
                                !perf_complete||engine_busy||backend_memory_busy)finish(BAD_COMMAND);
                                else begin reply_index<=0;state<=PROFILE_REPLY;end
                            DIAG_LEASE:if(!probe_features||configured!==1'b1||owned!==1'b0||engine_busy||history_busy||
                                backend_memory_busy||length!=16||frame_sequence==32'hffffffff||PROBE_END>MEMORY_BYTES)finish(BAD_COMMAND);
                                else begin load_words<=4;state<=LOAD_ADDR;end
                            READ_STREAM:if(!READ_STREAM_ENABLE||!READ_RANGE_ENABLE||!DIRECT_OUTPUT_ENABLE||
                                !HOST_BURST_ENABLE||!ENGINE_BURST_ENABLE||!configured||!owned||length!=0||
                                (MEMORY_PROBE_ENABLE&&!diag_lease)||engine_busy||backend_memory_busy||stream_busy||
                                address[4:0]!=0||arg0!=32'd3686400||address!=owned_output_base||
                                {1'b0,address}+{1'b0,arg0}!=owned_output_end||
                                {1'b0,address}+{1'b0,arg0}>MEMORY_BYTES)finish(BAD_COMMAND);
                                else begin ticks<=0;state<=STREAM_ARM;end
                            READ_RANGE:if(!READ_RANGE_ENABLE||!DIRECT_OUTPUT_ENABLE||!HOST_BURST_ENABLE||!ENGINE_BURST_ENABLE||
                                !configured||!owned||(MEMORY_PROBE_ENABLE&&!diag_lease)||engine_busy||backend_memory_busy||length!=0||address[4:0]!=0||
                                arg0<32||arg0>63168||arg0[4:0]!=0||address<owned_output_base||
                                {1'b0,address}+{1'b0,arg0}>owned_output_end||
                                {1'b0,address}+{1'b0,arg0}>MEMORY_BYTES)finish(BAD_COMMAND);
                                else begin done_arg0<=arg0;finish(0);end
                            WRITE,READ,RAW_READ:if((op==RAW_READ&&!DIRECT_OUTPUT_ENABLE)||!configured||address[4:0]!=0||
                                (MEMORY_PROBE_ENABLE&&(probe_transfer_in_window!==1'b1||(op==WRITE&&owned!==1'b0)))||
                                (op==WRITE&&(length<32||length>3008||length[4:0]!=0))||
                                ((op==READ||op==RAW_READ)&&(length!=0||arg0<32||arg0>3008||arg0[4:0]!=0))||
                                (op==RAW_READ&&(!owned||(MEMORY_PROBE_ENABLE&&!diag_lease)||engine_busy||backend_memory_busy||address<owned_output_base||
                                    {1'b0,address}+{1'b0,arg0}>owned_output_end))||
                                {1'b0,address}+{19'd0,(op==WRITE?length:arg0[13:0])}>MEMORY_BYTES)finish(BAD_COMMAND);
                                else begin transfer_bytes<=op==WRITE?length:arg0[13:0];bank_index<=0;state<=WRITE_CHECK;end
                            default:finish(BAD_COMMAND);
                        endcase
                    end
                    LOAD_ADDR:state<=LOAD_CAPTURE;
                    LOAD_CAPTURE:begin
                        words[load_index]<=payload_read_data;
                        if(load_index+1==load_words)state<=DECODE;
                        else begin load_index<=load_index+1'b1;state<=LOAD_ADDR;end
                    end
                    DECODE:case(op)
                        CONFIG:if(words[0]!=1||words[1]!=0)finish(BAD_COMMAND);
                            else begin bank_index<=0;state<=CONFIG_CHECK;end
                        EXEC:state<=EXEC_CHECK;
                        DIAG_LEASE:if(probe_lease_metadata_valid!==1'b1)finish(BAD_COMMAND);
                            else begin
                                owned<=1;diag_lease<=1;owned_id<={words[2],words[1]};
                                diag_last_lease_id<={words[2],words[1]};frame_sequence<=frame_sequence+1'b1;
                                owned_output_base<=PROBE_DATA_BASE[31:0];owned_output_end<=PROBE_DATA_END;
                                done_arg0<=frame_sequence+1'b1;finish(0);
                            end
                        RELEASE:if(words[0]!=1||words[1]!=frame_sequence||{words[3],words[2]}!=owned_id||
                            (MEMORY_PROBE_ENABLE&&probe_release_metadata_valid!==1'b1))finish(BAD_COMMAND);
                            else if(MEMORY_PROBE_ENABLE&&diag_lease)begin owned<=0;diag_lease<=0;finish(0);end
                            else state<=RELEASE_PULSE;
                        default:finish(BAD_COMMAND);
                    endcase
                    // Only this derivative rejects8-but-not32 bank strides.
                    // Reject before configuring or touching DDR; never round.
                    CONFIG_CHECK:begin
                        bank_base[bank_index]<=words[2+bank_index*3];bank_stride[bank_index]<=words[3+bank_index*3];bank_capacity[bank_index]<=words[4+bank_index*3];
                        checked_end<={32'd0,words[2+bank_index*3]}+{32'd0,words[4+bank_index*3]};
                        if(words[2+bank_index*3][4:0]!=0||words[3+bank_index*3]==0||words[3+bank_index*3][4:0]!=0||
                           words[4+bank_index*3]==0||words[4+bank_index*3][4:0]!=0||words[3+bank_index*3]>words[4+bank_index*3]||
                           (MEMORY_PROBE_ENABLE&&{1'b0,words[2+bank_index*3]}<PROBE_END&&
                            PROBE_BASE<{1'b0,words[2+bank_index*3]}+{1'b0,words[4+bank_index*3]})||
                           {32'd0,words[2+bank_index*3]}+{32'd0,words[4+bank_index*3]}>{31'd0,MEMORY_BYTES})finish(BAD_COMMAND);
                        else begin other_index<=0;state<=CONFIG_OVERLAP;end
                    end
                    CONFIG_OVERLAP:begin
                        if(other_index<bank_index&&{32'd0,bank_base[bank_index]}<{32'd0,bank_base[other_index]}+{32'd0,bank_capacity[other_index]}&&
                           {32'd0,bank_base[other_index]}<checked_end)finish(BAD_COMMAND);
                        else if(other_index<bank_index)other_index<=other_index+1'b1;
                        else if(bank_index==5)begin configured<=1;finish(0);end
                        else begin bank_index<=bank_index+1'b1;state<=CONFIG_CHECK;end
                    end
                    WRITE_CHECK:begin
                        if(op==WRITE&&{1'b0,address}<{1'b0,bank_base[bank_index]}+{1'b0,bank_capacity[bank_index]}&&
                           {1'b0,bank_base[bank_index]}<{1'b0,address}+{19'd0,transfer_bytes})finish(BAD_COMMAND);
                        else if(bank_index==5)begin
                            ticks<=0;
                            state<=HOST_BURST_ENABLE?HOST_START:
                                op==WRITE?WORD_LOW_ADDR:read_from_prefetch?CACHE_PRIME:WORD_REQUEST;
                        end
                        else bank_index<=bank_index+1'b1;
                    end
                    WORD_LOW_ADDR:state<=WORD_LOW_CAPTURE;
                    WORD_LOW_CAPTURE:begin word_value[31:0]<=payload_read_data;state<=WORD_HIGH_ADDR;end
                    WORD_HIGH_ADDR:state<=WORD_HIGH_CAPTURE;
                    WORD_HIGH_CAPTURE:begin word_value[63:32]<=payload_read_data;ticks<=0;state<=WORD_REQUEST;end
                    WORD_REQUEST:if(mem_req_valid&&mem_req_ready)begin ticks<=0;state<=WORD_RESPONSE;end
                        else if(ticks>=TIMEOUT_CYCLES-1)hard_failure(MEMORY_TIMEOUT);else ticks<=ticks+1'b1;
                    WORD_RESPONSE:if(mem_rsp_valid&&mem_rsp_ready)begin
                        ticks<=0;
                        if(mem_rsp_error)hard_failure(MEMORY_ERROR);
                        else if(canceled)state<=CANCEL_DRAIN;
                        else if(op==READ||op==RAW_READ)begin word_value<=mem_rsp_rdata;state<=READ_REPLY_LOW;end
                        else if(byte_index+8==transfer_bytes)begin done_arg0<={18'd0,transfer_bytes};finish(0);end
                        else begin byte_index<=byte_index+8;state<=WORD_LOW_ADDR;end
                    end else if(ticks>=TIMEOUT_CYCLES-1)hard_failure(MEMORY_TIMEOUT);else ticks<=ticks+1'b1;
                    READ_REPLY_LOW:begin reply_we<=1;reply_addr<=byte_index[11:2];reply_wdata<=word_value[31:0];state<=READ_REPLY_HIGH;end
                    READ_REPLY_HIGH:begin
                        reply_we<=1;reply_addr<=byte_index[11:2]+1'b1;reply_wdata<=word_value[63:32];
                        if(byte_index+8==transfer_bytes)begin
                            done_payload_bytes<=transfer_bytes;
                            // Speculation is confined to the currently owned
                            // output extent. General valid READs still use DDR.
                            if(REPLY_PREFETCH_ENABLE&&owned&&address>=owned_output_base&&
                               read_end<owned_output_end&&next_prefetch_bytes>=32&&next_prefetch_bytes[4:0]==0)begin
                                prefetch_pending<=1;prefetch_address<=read_end[31:0];
                                prefetch_bytes<=next_prefetch_bytes;prefetch_frame_id<=owned_id;
                                prefetch_sequence<=frame_sequence;prefetch_output_bank<=history_write_bank;
                            end
                            finish(0);
                        end else begin
                            byte_index<=byte_index+8;
                            if(read_from_prefetch)begin
                                // READ_REPLY_LOW already clocked the next SDPB
                                // address. Its output is stable on this edge.
                                word_value<=prefetch_word;state<=READ_REPLY_LOW;
                            end else state<=WORD_REQUEST;
                        end
                    end
                    CACHE_PRIME:state<=CACHE_CAPTURE;
                    CACHE_CAPTURE:begin word_value<=prefetch_word;state<=READ_REPLY_LOW;end
                    PREFETCH_REQUEST:if(mem_req_valid&&mem_req_ready)begin ticks<=0;state<=PREFETCH_RESPONSE;end
                        else if(ticks>=TIMEOUT_CYCLES-1)hard_failure(MEMORY_TIMEOUT);else ticks<=ticks+1'b1;
                    PREFETCH_RESPONSE:if(mem_rsp_valid&&mem_rsp_ready)begin
                        ticks<=0;
                        if(mem_rsp_error)hard_failure(MEMORY_ERROR);
                        else if(canceled)state<=CANCEL_DRAIN;
                        else if(prefetch_index+8==prefetch_bytes)state<=PREFETCH_COMPLETE;
                        else begin prefetch_index<=prefetch_index+8;state<=PREFETCH_REQUEST;end
                    end else if(ticks>=TIMEOUT_CYCLES-1)hard_failure(MEMORY_TIMEOUT);else ticks<=ticks+1'b1;
                    PREFETCH_COMPLETE:begin prefetch_valid<=1;state<=IDLE;end
                    HOST_START:if(h_cmd_ready)state<=HOST_RUN;
                    HOST_RUN:if(h_done_valid)begin
                        if(canceled)state<=CANCEL_DRAIN;
                        else if(h_done_error!=0||h_done_bytes!={18'd0,transfer_bytes})hard_failure(MEMORY_ERROR);
                        else begin
                            if(op==WRITE)done_arg0<={18'd0,transfer_bytes};
                            else done_payload_bytes<=transfer_bytes;
                            finish(0);
                        end
                    end
                    EXEC_CHECK:if(!exec_basic)finish(BAD_COMMAND);
                        else begin bank_index<=0;color_end<=input_color_end;state<=EXEC_BANK;end
                    EXEC_BANK:begin
                        bank_product<={32'd0,bank_stride[bank_index]}*(bank_index<2?{32'd0,words[6]}:{32'd0,words[8]});
                        state<=EXEC_BANK_CHECK;
                    end
                    EXEC_BANK_CHECK:begin
                        if((bank_index<2&&bank_stride[bank_index]<words[5]*4)||
                           (bank_index>=2&&bank_stride[bank_index]<words[7]*(bank_index<4?8:4))||
                           bank_product>{32'd0,bank_capacity[bank_index]}||
                           ({32'd0,words[15]}<{32'd0,bank_base[bank_index]}+{32'd0,bank_capacity[bank_index]}&&{32'd0,bank_base[bank_index]}<color_end))finish(BAD_COMMAND);
                        else begin
                            if(bank_index>=4)checked_output_bytes[bank_index[0]]<=bank_product[32:0];
                            if(bank_index==5)state<=FRAME_SUBMIT;
                            else begin bank_index<=bank_index+1'b1;state<=EXEC_BANK;end
                        end
                    end
                    FRAME_SUBMIT:if(history_frame_ready&&frame_submit)state<=FRAME_RUN;
                    FRAME_RUN:if(history_completion_valid)begin
                        if(canceled)state<=CANCEL_DRAIN;
                        else if(history_completion_status!=0||history_completion_id!={words[2],words[1]})hard_failure(FRAME_ERROR);
                        else begin
                            owned<=1;owned_id<=history_completion_id;frame_sequence<=frame_sequence+1'b1;
                            owned_output_base<=bank_base[output_index];
                            owned_output_end<={1'b0,bank_base[output_index]}+checked_output_bytes[history_write_bank];
                            reply_index<=0;state<=FRAME_REPLY;
                        end
                    end
                    FRAME_REPLY:begin
                        reply_we<=1;reply_addr<={2'd0,reply_index};
                        case(reply_index)
                            0:reply_wdata<=frame_sequence;
                            1:reply_wdata<=bank_base[output_index];
                            2:reply_wdata<=bank_stride[output_index];
                            3:reply_wdata<=bank_capacity[output_index];
                            4:reply_wdata<=engine_pixels;
                            default:reply_wdata<={31'd0,history_write_bank};
                        endcase
                        if(reply_index==5)begin done_payload_bytes<=24;finish(0);end else reply_index<=reply_index+1'b1;
                    end
                    PROFILE_REPLY:begin
                        // The counter bank is already frozen. Reuse the existing
                        // narrow reply write port; no snapshot copy or new RAM.
                        reply_we<=1;reply_addr<={2'd0,reply_index};
                        reply_wdata<=reply_index==2?(perf_word|32'h00000020):perf_word;
                        if(reply_index==19)begin done_payload_bytes<=80;finish(0);end
                        else reply_index<=reply_index+1'b1;
                    end
                    STREAM_ARM:begin
                        if(stream_arm_valid&&stream_arm_ready)begin
                            stream_pending<=1;
                            done_arg0<=arg0;done_arg1<=address;
                            done_arg2<=owned_id[31:0];done_arg3<=owned_id[63:32];
                            finish(0);
                        end else if(ticks>=TIMEOUT_CYCLES-1)hard_failure(MEMORY_TIMEOUT);
                        else ticks<=ticks+1'b1;
                    end
                    RELEASE_PULSE:if(history_release_ready)begin owned<=0;finish(0);end
                    RESET_WAIT:if(!soft_reset&&!engine_busy&&!backend_memory_busy&&!history_busy)begin
                        if(DIRECT_OUTPUT_ENABLE&&op==OPEN)
                            done_arg0<=(probe_features?32'd7:
                                READ_RANGE_ENABLE&&HOST_BURST_ENABLE&&ENGINE_BURST_ENABLE?32'd3:32'd1)|
                                (READ_STREAM_ENABLE?32'd8:32'd0);
                        finish(0);
                    end
                    COMPLETE:if(done_valid&&done_ready)begin done_valid<=0;state<=IDLE;end
                    CANCEL_DRAIN:if(!engine_busy&&!backend_memory_busy)begin
                        soft_reset<=1;session<=0;configured<=0;owned<=0;frame_sequence<=0;done_valid<=0;
                        diag_lease<=0;diag_last_lease_id<=0;stream_pending<=0;
                        if(!transport_reset)begin cancel_pending<=0;state<=IDLE;end
                    end
                    default:hard_failure(BAD_COMMAND);
                endcase
            end
            if(failed&&done_valid&&done_ready)done_valid<=0;
        end
    end
endmodule
