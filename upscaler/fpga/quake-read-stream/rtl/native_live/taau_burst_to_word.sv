// One row descriptor over the preserved single-outstanding 64-bit word port.
// This adapter changes no PCIe, CDC or DDR-controller protocol. A completion
// proves that every accepted word response (and read beat) was consumed.
// Fault completions do NOT prove that the downstream epoch has drained:
// fault remains sticky and no descriptor/word may be retried before reset.
module taau_burst_to_word #(
    parameter [32:0] MEMORY_BYTES=33'd1073741824,
    parameter integer TIMEOUT_CYCLES=1000000
)(
    input wire clk,rst,memory_fault,
    input wire desc_valid,output wire desc_ready,input wire desc_write,
    input wire [31:0] desc_addr,desc_bytes,input wire [15:0] desc_tag,
    input wire s_valid,output wire s_ready,input wire [255:0] s_data,
    input wire [31:0] s_keep,input wire s_last,
    output wire m_valid,input wire m_ready,output wire [255:0] m_data,
    output wire [31:0] m_keep,output wire m_last,
    output wire status_valid,input wire status_ready,
    output reg [3:0] status_code,output reg [15:0] status_tag,
    output reg [31:0] status_bytes,
    output reg fault,output wire busy,
    output wire mem_req_valid,input wire mem_req_ready,output wire mem_req_write,
    output wire [31:0] mem_req_addr,output wire [63:0] mem_req_wdata,
    output wire [7:0] mem_req_wstrb,
    input wire mem_rsp_valid,output wire mem_rsp_ready,
    input wire [63:0] mem_rsp_rdata,input wire mem_rsp_error
);
    localparam [2:0] IDLE=0,WRITE_CAPTURE=1,WORD_REQUEST=2,WORD_RESPONSE=3,
        READ_OFFER=4,STATUS=5,TERMINAL=6;
    localparam [3:0] BAD_LAYOUT=2,MEMORY_ERROR=3,MEMORY_TIMEOUT=4,MEMORY_PROTOCOL=5;
    reg [2:0] state;
    reg write_op;
    reg [31:0] length,offset,word_address;
    reg [1:0] word_lane;
    reg [255:0] beat_hold;
    reg [31:0] beat_keep;
    reg [31:0] ticks;

    // Keep the complete end and rounded final DDR burst inside the address
    // space. The legacy word adapter itself also guards each aligned burst.
    wire [32:0] descriptor_end={1'b0,desc_addr}+{1'b0,desc_bytes};
    wire [33:0] descriptor_padded_end=({1'b0,descriptor_end}+34'd31)&34'h3ffffffe0;
    wire descriptor_ok=desc_addr[4:0]==0&&desc_bytes!=0&&desc_bytes<=65536&&
        descriptor_end<={1'b0,MEMORY_BYTES}&&descriptor_padded_end<={1'b0,MEMORY_BYTES}&&
        descriptor_padded_end<=34'h080000000;
    wire [31:0] remaining=length-offset;
    wire [3:0] word_bytes=remaining>=8?4'd8:{1'b0,remaining[2:0]};
    wire [7:0] word_mask=8'hff>>(4'd8-word_bytes);
    wire [31:0] expected_keep=remaining>=32?32'hffffffff:
        32'hffffffff>>(6'd32-{1'b0,remaining[4:0]});
    wire expected_last=remaining<=32;
    wire [32:0] next_offset={1'b0,offset}+{29'd0,word_bytes};
    wire word_last=word_lane==3||remaining<=8;
    wire descriptor_fire=desc_valid&&desc_ready;
    wire write_fire=s_valid&&s_ready;
    wire request_fire=mem_req_valid&&mem_req_ready;
    wire response_fire=mem_rsp_valid&&mem_rsp_ready;
    wire read_fire=m_valid&&m_ready;
    wire completion_fire=status_valid&&status_ready;
    // A peer may offer a zero-latency response on request acceptance, but
    // must hold it until the registered WORD_RESPONSE ready boundary.
    wire orphan_response=mem_rsp_valid&&state!=WORD_RESPONSE&&
        !(state==WORD_REQUEST&&mem_req_ready);
    wire progress=descriptor_fire||write_fire||request_fire||response_fire||read_fire||completion_fire;

    function automatic [63:0] byte_mask(input [7:0] keep);
        integer b;
        begin
            for(b=0;b<8;b=b+1)byte_mask[b*8+:8]={8{keep[b]}};
        end
    endfunction
    assign busy=state!=IDLE||fault||memory_fault;
    assign desc_ready=!rst&&!fault&&!memory_fault&&!mem_rsp_valid&&state==IDLE;
    assign s_ready=!rst&&!fault&&!memory_fault&&state==WRITE_CAPTURE;
    assign mem_req_valid=!rst&&!fault&&!memory_fault&&state==WORD_REQUEST;
    assign mem_req_write=write_op;
    assign mem_req_addr=word_address;
    assign mem_req_wdata=write_op?beat_hold[word_lane*64+:64]:64'd0;
    assign mem_req_wstrb=write_op?(beat_keep[word_lane*8+:8]&word_mask):8'd0;
    assign mem_rsp_ready=!rst&&state==WORD_RESPONSE;
    // Already offered reads/status are immutable even when a later fault
    // quarantines the epoch. Their consumer may stall until common reset.
    assign m_valid=!rst&&state==READ_OFFER;
    assign m_data=beat_hold;
    assign m_keep=beat_keep;
    assign m_last=offset==length;
    assign status_valid=!rst&&state==STATUS;

    task automatic poison(input [3:0] code);
        begin
            fault<=1;
            if(state==IDLE)state<=TERMINAL;
            else if(state==STATUS)begin
                if(completion_fire)state<=TERMINAL;
            end else begin
                status_code<=code;
                if(state!=READ_OFFER||read_fire)state<=STATUS;
            end
        end
    endtask
    always @(posedge clk)begin
        if(rst)begin
            state<=IDLE;write_op<=0;length<=0;offset<=0;word_address<=0;word_lane<=0;
            beat_hold<=0;beat_keep<=0;ticks<=0;status_code<=0;status_tag<=0;status_bytes<=0;fault<=0;
        end else begin
            if(state==IDLE||state==STATUS||state==TERMINAL||progress)ticks<=0;
            else if(!fault)ticks<=ticks+1'b1;
            if(!fault&&memory_fault)poison(MEMORY_ERROR);
            else if(!fault&&orphan_response)poison(MEMORY_PROTOCOL);
            else if(!fault&&state!=IDLE&&state!=STATUS&&state!=TERMINAL&&
                !progress&&ticks>=TIMEOUT_CYCLES-1)poison(MEMORY_TIMEOUT);
            else if(fault)begin
                if(state==READ_OFFER&&read_fire)state<=STATUS;
                else if(state==STATUS&&completion_fire)state<=TERMINAL;
            end else case(state)
                IDLE:if(descriptor_fire)begin
                    write_op<=desc_write;length<=desc_bytes;offset<=0;word_address<=desc_addr;
                    word_lane<=0;beat_hold<=0;status_tag<=desc_tag;status_bytes<=0;
                    status_code<=descriptor_ok?4'd0:BAD_LAYOUT;
                    beat_keep<=desc_bytes>=32?32'hffffffff:
                        32'hffffffff>>(6'd32-{1'b0,desc_bytes[4:0]});
                    state<=!descriptor_ok?STATUS:desc_write?WRITE_CAPTURE:WORD_REQUEST;
                end
                WRITE_CAPTURE:if(write_fire)begin
                    if((s_keep&~expected_keep)!=0||s_last!=expected_last)poison(MEMORY_PROTOCOL);
                    else begin beat_hold<=s_data;beat_keep<=s_keep;word_lane<=0;state<=WORD_REQUEST;end
                end
                WORD_REQUEST:if(request_fire)state<=WORD_RESPONSE;
                WORD_RESPONSE:if(response_fire)begin
                    if(mem_rsp_error)poison(MEMORY_ERROR);
                    else begin
                        status_bytes<=next_offset[31:0];offset<=next_offset[31:0];
                        word_address<=word_address+32'd8;
                        if(!write_op)begin
                            beat_hold[word_lane*64+:64]<=mem_rsp_rdata&byte_mask(word_mask);
                            if(word_last)state<=READ_OFFER;
                            else begin word_lane<=word_lane+1'b1;state<=WORD_REQUEST;end
                        end else if(next_offset>={1'b0,length})state<=STATUS;
                        else if(word_lane==3)state<=WRITE_CAPTURE;
                        else begin word_lane<=word_lane+1'b1;state<=WORD_REQUEST;end
                    end
                end
                READ_OFFER:if(read_fire)begin
                    if(offset==length)state<=STATUS;
                    else begin
                        beat_hold<=0;beat_keep<=expected_keep;word_lane<=0;state<=WORD_REQUEST;
                    end
                end
                STATUS:if(completion_fire)state<=IDLE;
                TERMINAL:begin end
                default:poison(MEMORY_PROTOCOL);
            endcase
        end
    end
endmodule
