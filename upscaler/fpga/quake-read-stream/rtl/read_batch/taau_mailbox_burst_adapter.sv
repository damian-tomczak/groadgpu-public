// One validated mailbox span on the existing 256-bit DDR burst fabric.
// The payload RAM remains owned until accepted work drains. Cancellation
// suppresses reply publication, while an accepted descriptor still consumes
// every write beat/read response and its matching completion status.
module taau_mailbox_burst_adapter #(
    parameter [32:0] MEMORY_BYTES=33'd1073741824,
    parameter integer TIMEOUT_CYCLES=1000000,
    parameter integer MAX_BYTES=3008,
    parameter integer WIDE_WRITE_ENABLE=0
)(
    input wire clk,rst,memory_fault,cancel,
    input wire cmd_valid,output wire cmd_ready,input wire cmd_write,
    input wire [31:0] cmd_addr,input wire [13:0] cmd_bytes,
    output wire [9:0] payload_read_addr,input wire [31:0] payload_read_data,
    output wire reply_we,output wire [9:0] reply_addr,output wire [31:0] reply_wdata,
    output reg done_valid,input wire done_ready,output reg [3:0] done_error,
    output reg [31:0] done_bytes,output reg fault,output wire busy,
    output wire desc_valid,input wire desc_ready,output wire desc_write,
    output wire [31:0] desc_addr,desc_bytes,output wire [15:0] desc_tag,
    output wire s_valid,input wire s_ready,output wire [255:0] s_data,
    output wire [31:0] s_keep,output wire s_last,
    input wire m_valid,output wire m_ready,input wire [255:0] m_data,
    input wire [31:0] m_keep,input wire m_last,
    input wire status_valid,output wire status_ready,input wire [3:0] status_code,
    input wire [15:0] status_tag,input wire [31:0] status_bytes,
    input wire [255:0] payload_read_row
);
    localparam [3:0] IDLE=0,DESCRIPTOR=1,WRITE_ADDRESS=2,WRITE_CAPTURE=3,
        WRITE_SEND=4,READ_WAIT=5,READ_REPLY=6,WAIT_COMPLETE=7,COMPLETE=8,TERMINAL=9;
    localparam [3:0] OK=0,BAD_COMMAND=1,BAD_RESPONSE=2,TIMEOUT=3,CANCELED=4,MEMORY_ERROR=5;
    reg [3:0] state;
    reg write_op,claimed,status_seen,data_complete,canceled,last_read_seen;
    reg [31:0] address;
    reg [13:0] bytes,remaining;
    reg [15:0] tag;
    reg [9:0] word_index;
    reg [2:0] lane;
    reg [255:0] beat;
    wire [255:0] transfer_beat;
    reg [31:0] watchdog;
    wire descriptor_fire=desc_valid&&desc_ready;
    wire write_fire=s_valid&&s_ready;
    wire read_fire=m_valid&&m_ready;
    wire status_fire=status_valid&&status_ready;
    wire progress=descriptor_fire||write_fire||read_fire||status_fire||
        state==WRITE_CAPTURE||state==READ_REPLY;
    wire response_owner=claimed||descriptor_fire;

    assign busy=state!=IDLE||done_valid||fault;
    assign cmd_ready=!rst&&!memory_fault&&!fault&&state==IDLE&&!done_valid&&!cancel;
    assign payload_read_addr=word_index;
    assign reply_we=!rst&&!fault&&!cancel&&!canceled&&state==READ_REPLY;
    assign reply_addr=word_index;
    assign reply_wdata=transfer_beat[lane*32+:32];
    // A stalled descriptor stays asserted even after cancellation. The
    // arbiter may already hold a reservation for these exact fields.
    assign desc_valid=!rst&&!fault&&!memory_fault&&state==DESCRIPTOR;
    assign desc_write=write_op;
    assign desc_addr=address;
    assign desc_bytes={18'd0,bytes};
    assign desc_tag=tag;
    assign s_valid=!rst&&!fault&&!memory_fault&&state==WRITE_SEND;
    assign s_data=transfer_beat;
    assign s_keep=32'hffffffff;
    assign s_last=remaining==32;
    assign m_ready=!rst&&!fault&&!memory_fault&&state==READ_WAIT;
    assign status_ready=!rst&&!fault&&!memory_fault&&claimed&&!status_seen;

    generate if(WIDE_WRITE_ENABLE)begin:wide_payload
        (* syn_preserve=1 *) reg capture_write_row=0;
        reg [255:0] data;
        // Payload ownership and public VALID stay in the control machine.
        // Its address phase supplies a registered enable for the synchronous
        // packet RAM, without the fault/reset/status cone on 256 data enables.
        always @(posedge clk)begin
            if(rst)capture_write_row<=0;
            else capture_write_row<=state==WRITE_ADDRESS;
            if(capture_write_row)data<=payload_read_row;
            else if(state==READ_WAIT&&m_valid)data<=m_data;
        end
        // These opaque bytes need no reset. Every valid use follows capture.
        // A fault may capture unused bytes while the control machine retires
        // the transaction, but it cannot publish or submit those bytes.
        assign transfer_beat=data;
    end else begin:scalar_payload
        assign transfer_beat=beat;
    end endgenerate

    task automatic terminate(input [3:0] error);
        begin
            fault<=1;done_valid<=1;done_error<=error;done_bytes<=0;state<=TERMINAL;
        end
    endtask
    // Private command fields capture on local idle presentation. Public
    // admission below validates the command and owns every subsequent use.
    // A rejected capture is discarded while the state remains idle or faults.
    // Leaving IDLE holds the complete tuple through descriptor backpressure.
    always @(posedge clk)begin
        if(state==IDLE&&cmd_valid)begin
            write_op<=cmd_write;address<=cmd_addr;bytes<=cmd_bytes;
        end
    end
    always @(posedge clk)begin
        if(rst)begin
            state<=IDLE;claimed<=0;status_seen<=0;data_complete<=0;
            canceled<=0;last_read_seen<=0;remaining<=0;tag<=0;
            word_index<=0;lane<=0;beat<=0;watchdog<=0;
            done_valid<=0;done_error<=0;done_bytes<=0;fault<=0;
        end else begin
            if(cancel)canceled<=1;
            if(state==IDLE||state==COMPLETE||progress)watchdog<=0;
            else if(!fault)watchdog<=watchdog+1'b1;
            if(!fault)begin
                if(memory_fault)terminate(MEMORY_ERROR);
                else if((m_valid&&(!response_owner||write_op||last_read_seen))||
                        (status_valid&&(!response_owner||status_seen)))terminate(BAD_RESPONSE);
                else if(state!=IDLE&&state!=COMPLETE&&!progress&&watchdog>=TIMEOUT_CYCLES-1)
                    terminate(TIMEOUT);
                else if(status_fire&&(status_code!=0||status_tag!=tag||status_bytes!={18'd0,bytes}))
                    terminate(BAD_RESPONSE);
                else begin
                    if(status_fire)status_seen<=1;
                    case(state)
                        IDLE:if(cmd_valid&&cmd_ready)begin
                            remaining<=cmd_bytes;
                            tag<=tag+1'b1;word_index<=0;lane<=0;beat<=0;
                            claimed<=0;status_seen<=0;data_complete<=0;canceled<=0;last_read_seen<=0;
                            done_error<=0;done_bytes<=0;
                            if(cmd_addr[4:0]!=0||cmd_bytes<32||cmd_bytes>MAX_BYTES||cmd_bytes[4:0]!=0||
                               {1'b0,cmd_addr}+{19'd0,cmd_bytes}>MEMORY_BYTES)begin
                                done_valid<=1;done_error<=BAD_COMMAND;state<=COMPLETE;
                            end else state<=cmd_write?WRITE_ADDRESS:DESCRIPTOR;
                        end
                        WRITE_ADDRESS:begin
                            if((cancel||canceled)&&!claimed)begin
                                done_valid<=1;done_error<=CANCELED;state<=COMPLETE;
                            end else state<=WRITE_CAPTURE;
                        end
                        WRITE_CAPTURE:begin
                            if(WIDE_WRITE_ENABLE)begin
                                // wide_payload captures this row in parallel.
                                state <= claimed ? WRITE_SEND : DESCRIPTOR;
                            end else begin
                                beat[lane*32+:32]<=payload_read_data;
                                word_index<=word_index+1'b1;
                                if(lane==7)begin lane<=0;state<=claimed?WRITE_SEND:DESCRIPTOR;end
                                else begin lane<=lane+1'b1;state<=WRITE_ADDRESS;end
                            end
                        end
                        DESCRIPTOR:if(descriptor_fire)begin
                            claimed<=1;
                            state<=write_op?WRITE_SEND:READ_WAIT;
                        end
                        WRITE_SEND:if(write_fire)begin
                            remaining<=remaining-14'd32;
                            if(WIDE_WRITE_ENABLE) word_index <= word_index + 10'd8;
                            if(remaining==32)begin data_complete<=1;state<=WAIT_COMPLETE;end
                            else state<=WRITE_ADDRESS;
                        end
                        READ_WAIT:if(read_fire)begin
                            if(m_keep!=32'hffffffff||m_last!=(remaining==32))terminate(BAD_RESPONSE);
                            else begin
                                beat<=m_data;lane<=0;remaining<=remaining-14'd32;
                                if(remaining==32)last_read_seen<=1;
                                state<=READ_REPLY;
                            end
                        end
                        READ_REPLY:begin
                            word_index<=word_index+1'b1;
                            if(lane==7)begin
                                lane<=0;
                                if(remaining==0)begin data_complete<=1;state<=WAIT_COMPLETE;end
                                else state<=READ_WAIT;
                            end else lane<=lane+1'b1;
                        end
                        WAIT_COMPLETE:if(data_complete&&(status_seen||status_fire))begin
                            claimed<=0;done_valid<=1;
                            done_error<=canceled||cancel?CANCELED:OK;
                            done_bytes<=canceled||cancel?0:{18'd0,bytes};state<=COMPLETE;
                        end
                        COMPLETE:if(done_valid&&done_ready)begin done_valid<=0;state<=IDLE;end
                        default:terminate(BAD_RESPONSE);
                    endcase
                end
            end
            if(fault&&done_valid&&done_ready)done_valid<=0;
        end
    end
endmodule
