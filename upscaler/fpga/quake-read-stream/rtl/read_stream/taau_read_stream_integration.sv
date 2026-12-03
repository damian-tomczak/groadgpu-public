// One opt-in stream owner beside the preserved mailbox and DDR burst fabric.
// Native IDLE and queue signals remain raw inputs. This wrapper never feeds a
// synthetic busy indication back into the vendor command admission logic.
module taau_read_stream_integration #(
    parameter [32:0] MEMORY_BYTES=33'd1073741824,
    parameter integer TIMEOUT_CYCLES=1000000
)(
    input wire s_clk,p_clk,reset_async,s_cancel,memory_fault,
    input wire stream_arm_valid,output wire stream_arm_ready,
    input wire [31:0] stream_arm_addr,stream_arm_bytes,
    input wire stream_header_valid,input wire [511:0] stream_header,
    output wire stream_done_valid,input wire stream_done_ready,
    output wire [3:0] stream_done_error,output wire [31:0] stream_done_bytes,
    output wire stream_busy,stream_fault,
    input wire p_host_valid,input wire [63:0] p_host_addr,
    input wire [31:0] p_host_length_dw,input wire [7:0] p_host_tag,
    input wire p_run,p_link,p_c2h_enable,p_queue_full,p_queue_empty,p_idle,
    output wire p_native_valid,output wire [63:0] p_native_addr,
    output wire [31:0] p_native_length_dw,output wire [7:0] p_native_tag,
    output wire p_mailbox_valid,p_mailbox_req_en,
    input wire p_ram_req_en,input wire [63:0] p_ram_req_addr,
    input wire [11:0] p_ram_req_len,
    input wire [255:0] p_mailbox_data,output wire [255:0] p_ram_reply_data,
    output wire p_busy,p_fault,
    input wire service_desc_valid,output wire service_desc_ready,input wire service_desc_write,
    input wire [31:0] service_desc_addr,service_desc_bytes,input wire [15:0] service_desc_tag,
    input wire service_s_valid,output wire service_s_ready,input wire [255:0] service_s_data,
    input wire [31:0] service_s_keep,input wire service_s_last,
    output wire service_m_valid,input wire service_m_ready,output wire [255:0] service_m_data,
    output wire [31:0] service_m_keep,output wire service_m_last,
    output wire service_status_valid,input wire service_status_ready,
    output wire [3:0] service_status_code,output wire [15:0] service_status_tag,
    output wire [31:0] service_status_bytes,
    output wire burst_desc_valid,input wire burst_desc_ready,output wire burst_desc_write,
    output wire [31:0] burst_desc_addr,burst_desc_bytes,output wire [15:0] burst_desc_tag,
    output wire burst_s_valid,input wire burst_s_ready,output wire [255:0] burst_s_data,
    output wire [31:0] burst_s_keep,output wire burst_s_last,
    input wire burst_m_valid,output wire burst_m_ready,input wire [255:0] burst_m_data,
    input wire [31:0] burst_m_keep,input wire burst_m_last,
    input wire burst_status_valid,output wire burst_status_ready,input wire [3:0] burst_status_code,
    input wire [15:0] burst_status_tag,input wire [31:0] burst_status_bytes
);
    reg pending,header_ready,issued,local_fault;
    reg [31:0] saved_addr,saved_bytes;
    reg [511:0] saved_header;
    wire core_arm_ready,core_done_valid,core_busy,core_fault,arbiter_fault;
    wire [3:0] core_done_error;
    wire [31:0] core_done_bytes;
    wire core_arm_valid=pending&&header_ready&&!issued&&!local_fault&&!arbiter_fault&&!s_cancel;
    wire local_done=local_fault&&pending&&!issued;
    assign stream_arm_ready=!reset_async&&!pending&&!core_busy&&!stream_fault&&!s_cancel;
    assign stream_done_valid=core_done_valid||local_done;
    assign stream_done_error=local_done?4'd7:core_done_error;
    assign stream_done_bytes=local_done?32'd0:core_done_bytes;
    assign stream_busy=pending||core_busy||local_fault||arbiter_fault;
    assign stream_fault=local_fault||core_fault||arbiter_fault;
    wire header_matches=stream_header[31:0]==32'h36524d54&&
        stream_header[63:32]==32'h0006000c&&stream_header[223:192]==32'd2&&
        stream_header[255:224]==0&&stream_header[287:256]==saved_addr&&
        stream_header[319:288]==0&&stream_header[351:320]==saved_bytes&&
        stream_header[383:352]==saved_addr&&stream_header[511:480]==0;
    always @(posedge s_clk or posedge reset_async)begin
        if(reset_async)begin
            pending<=0;header_ready<=0;issued<=0;local_fault<=0;
            saved_addr<=0;saved_bytes<=0;saved_header<=0;
        end else begin
            if(stream_arm_valid&&stream_arm_ready)begin
                pending<=1;header_ready<=0;issued<=0;
                saved_addr<=stream_arm_addr;saved_bytes<=stream_arm_bytes;
            end
            if(stream_header_valid)begin
                if(!pending||header_ready||issued||header_matches!==1'b1)local_fault<=1;
                else begin saved_header<=stream_header;header_ready<=1;end
            end
            if((s_cancel||memory_fault||arbiter_fault)&&pending)local_fault<=1;
            if(core_arm_valid&&core_arm_ready)issued<=1;
            if(stream_done_valid&&stream_done_ready)begin
                pending<=0;header_ready<=0;issued<=0;
            end
        end
    end

    wire host_take,source_select,core_native_valid;
    wire [63:0] core_native_addr;
    wire [31:0] core_native_length_dw;
    wire [7:0] core_native_tag;
    wire [255:0] core_ram_data;
    // Consume the virtual frame and final FENCE before either legacy consumer.
    // A normal control reply can still pass while the stream is only armed.
    assign p_mailbox_valid=p_host_valid&&!host_take;
    assign p_mailbox_req_en=p_ram_req_en&&!source_select;
    assign p_native_valid=core_native_valid||(p_host_valid&&!host_take);
    assign p_native_addr=core_native_valid?core_native_addr:p_host_addr;
    assign p_native_length_dw=core_native_valid?core_native_length_dw:p_host_length_dw;
    assign p_native_tag=core_native_valid?core_native_tag:p_host_tag;
    assign p_ram_reply_data=source_select?core_ram_data:p_mailbox_data;

    wire core_desc_valid,core_desc_ready,core_desc_write;
    wire [31:0] core_desc_addr,core_desc_bytes;
    wire [15:0] core_desc_tag;
    wire core_m_valid,core_m_ready,core_m_last,core_status_valid,core_status_ready;
    wire [255:0] core_m_data;
    wire [31:0] core_m_keep,core_status_bytes;
    wire [3:0] core_status_code;
    wire [15:0] core_status_tag;
    taau_dma_read_stream #(.MEMORY_BYTES(MEMORY_BYTES),.TIMEOUT_CYCLES(TIMEOUT_CYCLES)) u_stream(
        .s_clk(s_clk),.p_clk(p_clk),.reset_async(reset_async),
        .s_cancel(s_cancel||memory_fault||local_fault||arbiter_fault),
        .s_arm_valid(core_arm_valid),.s_arm_ready(core_arm_ready),
        .s_arm_addr(saved_addr),.s_arm_bytes(saved_bytes),.s_arm_header(saved_header),
        .s_done_valid(core_done_valid),.s_done_ready(stream_done_ready&&!local_done),
        .s_done_error(core_done_error),.s_done_bytes(core_done_bytes),.s_busy(core_busy),.s_fault(core_fault),
        .p_host_valid(p_host_valid),.p_host_addr(p_host_addr),.p_host_length_dw(p_host_length_dw),
        .p_host_tag(p_host_tag),.p_host_take(host_take),
        .p_native_valid(core_native_valid),.p_native_addr(core_native_addr),
        .p_native_length_dw(core_native_length_dw),.p_native_tag(core_native_tag),
        .p_run(p_run),.p_link(p_link),.p_c2h_enable(p_c2h_enable),
        .p_queue_full(p_queue_full),.p_queue_empty(p_queue_empty),.p_idle(p_idle),
        .p_ram_req_en(p_ram_req_en),.p_ram_req_addr(p_ram_req_addr),.p_ram_req_len(p_ram_req_len),
        .p_source_select(source_select),.p_ram_reply_data(core_ram_data),.p_busy(p_busy),.p_fault(p_fault),
        .burst_desc_valid(core_desc_valid),.burst_desc_ready(core_desc_ready),.burst_desc_write(core_desc_write),
        .burst_desc_addr(core_desc_addr),.burst_desc_bytes(core_desc_bytes),.burst_desc_tag(core_desc_tag),
        .burst_m_valid(core_m_valid),.burst_m_ready(core_m_ready),.burst_m_data(core_m_data),
        .burst_m_keep(core_m_keep),.burst_m_last(core_m_last),
        .burst_status_valid(core_status_valid),.burst_status_ready(core_status_ready),
        .burst_status_code(core_status_code),.burst_status_tag(core_status_tag),.burst_status_bytes(core_status_bytes)
    );
    wire [1:0] client_desc_ready,client_s_ready,client_m_valid,client_m_last,client_status_valid;
    wire [511:0] client_m_data;
    wire [63:0] client_m_keep,client_status_bytes;
    wire [7:0] client_status_code;
    wire [31:0] client_status_tag;
    assign service_desc_ready=client_desc_ready[0];assign core_desc_ready=client_desc_ready[1];
    assign service_s_ready=client_s_ready[0];
    assign service_m_valid=client_m_valid[0];assign core_m_valid=client_m_valid[1];
    assign service_m_data=client_m_data[255:0];assign core_m_data=client_m_data[511:256];
    assign service_m_keep=client_m_keep[31:0];assign core_m_keep=client_m_keep[63:32];
    assign service_m_last=client_m_last[0];assign core_m_last=client_m_last[1];
    assign service_status_valid=client_status_valid[0];assign core_status_valid=client_status_valid[1];
    assign service_status_code=client_status_code[3:0];assign core_status_code=client_status_code[7:4];
    assign service_status_tag=client_status_tag[15:0];assign core_status_tag=client_status_tag[31:16];
    assign service_status_bytes=client_status_bytes[31:0];assign core_status_bytes=client_status_bytes[63:32];
    taau_burst_arbiter2 u_memory_owner(
        .clk(s_clk),.rst(reset_async),.memory_fault(memory_fault),
        .c_desc_valid({core_desc_valid,service_desc_valid}),.c_desc_ready(client_desc_ready),
        .c_desc_write({core_desc_write,service_desc_write}),
        .c_desc_addr({core_desc_addr,service_desc_addr}),.c_desc_bytes({core_desc_bytes,service_desc_bytes}),
        .c_desc_tag({core_desc_tag,service_desc_tag}),
        .c_s_valid({1'b0,service_s_valid}),.c_s_ready(client_s_ready),
        .c_s_data({256'd0,service_s_data}),.c_s_keep({32'd0,service_s_keep}),.c_s_last({1'b0,service_s_last}),
        .c_m_valid(client_m_valid),.c_m_ready({core_m_ready,service_m_ready}),
        .c_m_data(client_m_data),.c_m_keep(client_m_keep),.c_m_last(client_m_last),
        .c_status_valid(client_status_valid),.c_status_ready({core_status_ready,service_status_ready}),
        .c_status_code(client_status_code),.c_status_tag(client_status_tag),.c_status_bytes(client_status_bytes),
        .desc_valid(burst_desc_valid),.desc_ready(burst_desc_ready),.desc_write(burst_desc_write),
        .desc_addr(burst_desc_addr),.desc_bytes(burst_desc_bytes),.desc_tag(burst_desc_tag),
        .s_valid(burst_s_valid),.s_ready(burst_s_ready),.s_data(burst_s_data),
        .s_keep(burst_s_keep),.s_last(burst_s_last),
        .m_valid(burst_m_valid),.m_ready(burst_m_ready),.m_data(burst_m_data),
        .m_keep(burst_m_keep),.m_last(burst_m_last),
        .status_valid(burst_status_valid),.status_ready(burst_status_ready),.status_code(burst_status_code),
        .status_tag(burst_status_tag),.status_bytes(burst_status_bytes),
        .fault(arbiter_fault),.busy(),.owner_valid(),.owner_index()
    );
endmodule
