// Two source-domain burst clients. Round-robin reservations are registered so
// a stalled descriptor cannot change owner when the other client arrives.
// Ownership is retained until its exact tagged completion is accepted. No
// timeout/reset is used to steal a live descriptor. Compose two instances for
// engine/mailbox/legacy; all clients share the same DDR transaction epoch.
module taau_burst_arbiter2(
    input wire clk,input wire rst,input wire memory_fault,
    input wire [1:0] c_desc_valid,output wire [1:0] c_desc_ready,
    input wire [1:0] c_desc_write,input wire [63:0] c_desc_addr,c_desc_bytes,
    input wire [31:0] c_desc_tag,
    input wire [1:0] c_s_valid,output wire [1:0] c_s_ready,
    input wire [511:0] c_s_data,input wire [63:0] c_s_keep,input wire [1:0] c_s_last,
    output wire [1:0] c_m_valid,input wire [1:0] c_m_ready,
    output wire [511:0] c_m_data,output wire [63:0] c_m_keep,output wire [1:0] c_m_last,
    output wire [1:0] c_status_valid,input wire [1:0] c_status_ready,
    output wire [7:0] c_status_code,output wire [31:0] c_status_tag,
    output wire [63:0] c_status_bytes,
    output wire desc_valid,input wire desc_ready,output wire desc_write,
    output wire [31:0] desc_addr,desc_bytes,output wire [15:0] desc_tag,
    output wire s_valid,input wire s_ready,output wire [255:0] s_data,
    output wire [31:0] s_keep,output wire s_last,
    input wire m_valid,output wire m_ready,input wire [255:0] m_data,
    input wire [31:0] m_keep,input wire m_last,
    input wire status_valid,output wire status_ready,input wire [3:0] status_code,
    input wire [15:0] status_tag,input wire [31:0] status_bytes,
    output reg fault,output wire busy,output wire owner_valid,output wire owner_index
);
    localparam [1:0] IDLE=0,RESERVED=1,ACTIVE=2;
    reg [1:0] state;
    reg owner,next_owner,write_op;
    reg [15:0] tag;
    reg [31:0] length;
    wire reserve=state==RESERVED&&!rst;
    wire active=state==ACTIVE&&!rst;
    assign busy=state!=IDLE||fault||memory_fault;
    assign owner_valid=state!=IDLE;assign owner_index=owner;
    assign desc_valid=reserve&&!fault&&!memory_fault&&c_desc_valid[owner];
    assign desc_write=c_desc_write[owner];
    assign desc_addr=c_desc_addr[owner*32+:32];
    assign desc_bytes=c_desc_bytes[owner*32+:32];
    assign desc_tag=c_desc_tag[owner*16+:16];
    assign c_desc_ready=reserve&&!fault&&!memory_fault?((owner?2'b10:2'b01)&{2{desc_ready}}):0;
    assign s_valid=active&&write_op&&c_s_valid[owner];
    assign s_data=c_s_data[owner*256+:256];assign s_keep=c_s_keep[owner*32+:32];
    assign s_last=c_s_last[owner];
    assign c_s_ready=active&&write_op?((owner?2'b10:2'b01)&{2{s_ready}}):0;
    assign c_m_valid=active&&!write_op?((owner?2'b10:2'b01)&{2{m_valid}}):0;
    assign c_m_data={2{m_data}};assign c_m_keep={2{m_keep}};assign c_m_last={2{m_last}};
    assign m_ready=active&&!write_op&&c_m_ready[owner];
    wire matched=status_tag==tag&&status_bytes<=length&&(status_code!=0||status_bytes==length);
    assign c_status_valid=active?((owner?2'b10:2'b01)&{2{status_valid}}):0;
    assign c_status_code={2{matched?status_code:4'd7}};
    assign c_status_tag={2{status_tag}};assign c_status_bytes={2{status_bytes}};
    assign status_ready=active&&c_status_ready[owner];
    always @(posedge clk)begin
        if(rst)begin state<=IDLE;owner<=0;next_owner<=0;write_op<=0;tag<=0;length<=0;fault<=0;end
        else begin
            if(memory_fault)fault<=1;
            if(status_valid&&!active)fault<=1;
            if(m_valid&&(!active||write_op))fault<=1;
            case(state)
                IDLE:if(!fault&&!memory_fault&&|c_desc_valid)begin
                    owner<=c_desc_valid[next_owner]?next_owner:!next_owner;state<=RESERVED;
                end
                RESERVED:if(desc_valid&&desc_ready)begin
                    tag<=desc_tag;length<=desc_bytes;write_op<=desc_write;state<=ACTIVE;
                end
                ACTIVE:if(status_valid&&status_ready)begin
                    if(!matched)fault<=1;
                    else begin next_owner<=!owner;state<=IDLE;end
                end
                default:begin fault<=1;state<=IDLE;end
            endcase
        end
    end
endmodule
