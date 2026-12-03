// Legacy one-word client of the burst fabric. It never resets/cancels the
// fabric and holds its claim through completion, including backpressure.
module taau_word_to_burst(
    input wire clk,input wire rst,input wire memory_fault,
    input wire req_valid,output wire req_ready,input wire req_write,
    input wire [31:0] req_addr,input wire [63:0] req_wdata,input wire [7:0] req_wstrb,
    output wire rsp_valid,input wire rsp_ready,output reg [63:0] rsp_rdata,
    output reg rsp_error,output reg fault,output wire busy,
    output wire desc_valid,input wire desc_ready,output wire desc_write,
    output wire [31:0] desc_addr,desc_bytes,output wire [15:0] desc_tag,
    output wire s_valid,input wire s_ready,output wire [255:0] s_data,
    output wire [31:0] s_keep,output wire s_last,
    input wire m_valid,output wire m_ready,input wire [255:0] m_data,
    input wire [31:0] m_keep,input wire m_last,
    input wire status_valid,output wire status_ready,input wire [3:0] status_code,
    input wire [15:0] status_tag,input wire [31:0] status_bytes
);
    localparam [2:0] IDLE=0,DESC=1,WRITE=2,WAIT=3,RESPONSE=4;
    reg [2:0] state;
    reg write_op,read_seen;
    reg [31:0] address;
    reg [63:0] value;
    reg [7:0] strobe;
    reg [15:0] tag;
    wire [7:0] shift={address[4:3],6'b0};
    assign busy=state!=IDLE||fault||memory_fault;
    assign req_ready=!rst&&!fault&&!memory_fault&&state==IDLE;
    assign rsp_valid=!rst&&state==RESPONSE;
    assign desc_valid=!rst&&state==DESC;
    assign desc_write=write_op;assign desc_addr={address[31:5],5'b0};
    assign desc_bytes=32;assign desc_tag=tag;
    assign s_valid=!rst&&state==WRITE;assign s_data={192'b0,value}<<shift;
    assign s_keep={24'b0,strobe}<<{address[4:3],3'b0};assign s_last=1;
    assign m_ready=!rst&&state==WAIT&&!write_op&&!read_seen;
    assign status_ready=!rst&&state==WAIT;
    always @(posedge clk)begin
        if(rst)begin state<=IDLE;write_op<=0;read_seen<=0;address<=0;value<=0;strobe<=0;tag<=0;rsp_rdata<=0;rsp_error<=0;fault<=0;end
        else begin
            if(memory_fault)fault<=1;
            if(m_valid&&!(state==WAIT&&!write_op&&!read_seen))fault<=1;
            if(status_valid&&state!=WAIT)fault<=1;
            case(state)
                IDLE:if(req_valid&&req_ready)begin
                    write_op<=req_write;address<=req_addr;value<=req_wdata;strobe<=req_wstrb;
                    tag<=tag+1'b1;read_seen<=0;rsp_rdata<=0;rsp_error<=req_addr[2:0]!=0;
                    state<=req_addr[2:0]!=0?RESPONSE:DESC;
                end
                DESC:if(desc_valid&&desc_ready)state<=write_op?WRITE:WAIT;
                WRITE:if(s_valid&&s_ready)state<=WAIT;
                WAIT:begin
                    if(m_valid&&m_ready)begin
                        rsp_rdata<=m_data>>shift;read_seen<=1;
                        if(!m_last||m_keep!=32'hffffffff)begin rsp_error<=1;fault<=1;end
                    end
                    if(status_valid&&status_ready)begin
                        state<=RESPONSE;
                        if(status_code!=0||status_tag!=tag||status_bytes!=32||
                           (!write_op&&!(read_seen||(m_valid&&m_ready))))begin rsp_error<=1;fault<=1;end
                    end
                end
                RESPONSE:if(rsp_valid&&rsp_ready)state<=IDLE;
                default:begin fault<=1;state<=RESPONSE;rsp_error<=1;end
            endcase
        end
    end
endmodule
