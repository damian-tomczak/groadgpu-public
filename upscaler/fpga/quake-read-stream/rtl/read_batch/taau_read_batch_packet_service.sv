// Opt-in3072B v3 mailbox. Native PCIe controls are inputs only. Packet rows
// stream through a balanced256bit CRC each board clock; this is not GAO/debug.
module taau_read_batch_packet_service #(
    parameter integer TIMEOUT_CYCLES=100000000,
    parameter integer FAST_P_CLOCK_FALLING_CDC=0,
    parameter integer DOUBLE_REPLY_BUFFER=1,
    parameter integer DIRECT_OUTPUT_ENABLE=0,
    parameter integer READ_RANGE_ENABLE=0,
    parameter integer READ_STREAM_ENABLE=0
)(
    input wire sys_clk_p,rst_n,p_clk,p_reset,
    input wire h2c_valid,input wire [63:0] h2c_addr,input wire [31:0] h2c_length_dw,
    input wire c2h_valid,input wire [63:0] c2h_addr,input wire [31:0] c2h_length_dw,
    input wire ram_req_en,input wire [63:0] ram_req_addr,input wire [11:0] ram_req_len,
    input wire [255:0] native_ram_data,input wire native_ram_valid,
    output wire [255:0] ram_reply_data,
    input wire memory_fault,backend_failed,backend_idle,
    output wire board_reset,transport_reset,service_failed,
    output wire cmd_valid,input wire cmd_ready,
    output wire [15:0] cmd_opcode,output wire [13:0] cmd_payload_bytes,
    output wire [31:0] cmd_ddr_offset,cmd_flags,cmd_arg0,cmd_arg1,cmd_arg2,cmd_arg3,
    input wire [7:0] payload_read_addr,output wire [255:0] payload_read_data,
    input wire reply_we,input wire [7:0] reply_addr,input wire [255:0] reply_wdata,
    input wire done_valid,output wire done_ready,input wire [31:0] done_error,
    input wire [13:0] done_payload_bytes,input wire [31:0] done_arg0,done_arg1,done_arg2,done_arg3,
    output wire stream_header_valid,output wire [511:0] stream_header,
    output reg reply_commit
);
    (* ASYNC_REG="TRUE" *) reg [2:0] board_release=0,transport_release=0;
    always @(posedge sys_clk_p or negedge rst_n)begin
        if(!rst_n)board_release<=0;else board_release<={board_release[1:0],1'b1};
    end
    always @(posedge sys_clk_p or negedge rst_n or posedge p_reset)begin
        if(!rst_n||p_reset)transport_release<=0;else transport_release<={transport_release[1:0],1'b1};
    end
    assign board_reset=!board_release[2];assign transport_reset=!transport_release[2];
    localparam [4:0] IDLE=0,Q_PRIME=1,Q_STREAM=2,CHECK=3,CLEAR=4,ISSUE=5,
        BACKEND=6,HEADERS=7,R_PRIME=8,R_STREAM=9,CRC_WRITE=10,PUBLISH=11,
        RETIRE=12,DROP=13,CANCEL=14,RANGE_COUNT=15,PUBLISH_WAIT=16,RANGE_WAIT=17;
    localparam [31:0] E_PACKET=32'h424d0001,E_SEQUENCE=32'h424d0002,
        E_TRANSPORT=32'h424d0003,E_MEMORY=32'h424d0004,E_NOTREADY=32'h424d0005;
    reg [4:0] state;
    reg [31:0] header_words[0:15];
    reg [7:0] row_index;
    reg [31:0] crc,watchdog,result_error,result_arg0,result_arg1,result_arg2,result_arg3;
    reg [13:0] result_bytes;
    reg padding_bad,session_active,backend_owned,cancel_wait,protocol_failed,backend_protocol_bad;
    reg [63:0] session_nonce,last_sequence;
    reg request_retire,reply_publish,reply_more;
    // A bounded range reuses the existing immutable reply banks. Its one
    // request/sequence stays owned until all independently fenced chunks publish.
    reg range_active,range_admitted;
    reg [31:0] range_base,range_address;
    reg [15:0] range_bytes,range_remaining,range_count_remaining;
    reg [13:0] range_chunk_bytes;
    reg [4:0] range_chunk_index,range_chunk_count;
    wire is_range=READ_RANGE_ENABLE&&header_words[1][15:0]==16'd10;
    wire range_more=range_remaining>{2'd0,range_chunk_bytes};
    wire [16:0] range_next_remaining={1'b0,range_remaining}-{3'd0,range_chunk_bytes};
    wire [33:0] range_request_end={2'd0,header_words[8]}+{2'd0,header_words[10]};
    wire range_request_valid=DIRECT_OUTPUT_ENABLE&&DOUBLE_REPLY_BUFFER&&
        header_words[7]==0&&header_words[9]==0&&header_words[11]==0&&
        header_words[12]==0&&header_words[13]==0&&header_words[8][4:0]==0&&
        header_words[10]>=32&&header_words[10]<=63168&&header_words[10][4:0]==0&&
        range_request_end<=34'h0ffffffff;
    wire [31:0] request_magic=READ_STREAM_ENABLE?32'h36514d54:READ_RANGE_ENABLE?32'h35514d54:
        DIRECT_OUTPUT_ENABLE?32'h34514d54:32'h33514d54;
    wire [15:0] wire_version=READ_STREAM_ENABLE?16'd6:READ_RANGE_ENABLE?16'd5:DIRECT_OUTPUT_ENABLE?16'd4:16'd3;
    wire request_pending,transport_fault,reply_write_ready;
    wire [255:0] request_data,reply_data;
    wire [7:0] request_address=(state==BACKEND||backend_owned||cancel_wait)?8'd2+payload_read_addr:
        state==Q_STREAM&&row_index!=95?row_index+8'd1:row_index;
    wire [7:0] reply_crc_address=state==R_STREAM&&row_index!=95?row_index+8'd1:row_index;
    assign payload_read_data=request_data;
    assign cmd_valid=state==ISSUE&&!board_reset&&!transport_reset&&!cancel_wait;
    assign cmd_opcode=range_active&&range_admitted?16'd9:header_words[1][15:0];
    assign cmd_payload_bytes=header_words[7][13:0];
    assign cmd_ddr_offset=range_active&&range_admitted?range_address:header_words[8];
    assign cmd_flags=header_words[9];
    assign cmd_arg0=range_active&&range_admitted?{18'd0,range_chunk_bytes}:header_words[10];
    assign cmd_arg1=header_words[11];
    assign cmd_arg2=header_words[12];assign cmd_arg3=header_words[13];
    assign done_ready=state==BACKEND||cancel_wait||transport_reset||!backend_owned;
    assign service_failed=backend_failed||transport_fault||protocol_failed;
    wire [63:0] request_nonce={header_words[3],header_words[2]};
    wire [63:0] request_sequence={header_words[5],header_words[4]};
    wire is_open=header_words[1][15:0]==1;
    wire sequence_ok=is_open?(request_nonce!=0&&request_sequence==1&&(!session_active||request_nonce!=session_nonce)):
        (session_active&&request_nonce==session_nonce&&last_sequence!=64'hffffffffffffffff&&request_sequence==last_sequence+1'b1);
    wire packet_fields_valid=header_words[1][31:16]===wire_version&&header_words[6]===32'd0&&
        (header_words[7]>3008)===1'b0&&header_words[15]===32'd0&&
        padding_bad===1'b0&&header_words[14]===~crc;
    function automatic [31:0] reply_header(input integer n);
        begin case(n)
            0:reply_header=READ_STREAM_ENABLE?32'h36524d54:READ_RANGE_ENABLE?32'h35524d54:DIRECT_OUTPUT_ENABLE?32'h34524d54:32'h33524d54;
            1:reply_header=header_words[1];
            2,3,4,5:reply_header=header_words[n];
            6:reply_header=result_error==0?32'd2:32'd3;
            7:reply_header={18'd0,result_bytes};
            8:reply_header=range_active&&range_admitted?range_address:header_words[8];
            9:reply_header=0;
            10:reply_header=result_error!=0?result_error:
                range_active&&range_admitted?{27'd0,range_chunk_index}:result_arg0;
            11:reply_header=result_error!=0?0:
                range_active&&range_admitted?{16'd0,range_bytes}:result_arg1;
            12:reply_header=result_error!=0?0:
                range_active&&range_admitted?range_base:result_arg2;
            13:reply_header=result_error!=0?0:
                range_active&&range_admitted?{27'd0,range_chunk_count}:result_arg3;
            default:reply_header=0;
        endcase end
    endfunction
    assign stream_header_valid=READ_STREAM_ENABLE&&reply_publish&&
        header_words[1][15:0]==16'd12&&result_error==0&&!board_reset&&!transport_reset;
    // READ_STREAM has an empty successful control reply. Refer to each live
    // field explicitly so simulation and synthesis observe the same updates.
    assign stream_header={32'd0,~crc,result_arg3,result_arg2,result_arg1,result_arg0,
        32'd0,header_words[8],32'd0,32'd2,header_words[5],header_words[4],
        header_words[3],header_words[2],header_words[1],32'h36524d54};
    reg [255:0] front_data;
    integer j;
    always @*begin
        front_data=0;
        if(state==HEADERS||state==CRC_WRITE)begin
            for(integer n=0;n<8;n=n+1)
                front_data[n*32+:32]=reply_header((state==CRC_WRITE?1:row_index)*8+n);
            if(state==CRC_WRITE)front_data[192+:32]=~crc;
        end
    end
    wire ram_we=!board_reset&&!transport_reset&&!cancel_wait&&
        (state==BACKEND?(reply_we&&reply_addr<=93):(state==CLEAR||state==HEADERS||state==CRC_WRITE));
    wire [7:0] ram_address=state==BACKEND?8'd2+reply_addr:state==CRC_WRITE?8'd1:row_index;
    wire [255:0] ram_data=state==BACKEND?reply_wdata:front_data;
    reg [255:0] crc_data;
    always @*begin
        crc_data=state==Q_STREAM?request_data:reply_data;
        if(row_index==1)crc_data[192+:32]=0;
    end
    wire [31:0] next_crc;
    taau_bulk_crc256 crc_step(.crc_in(crc),.data_in(crc_data),.crc_out(next_crc));
    taau_read_batch_mailbox_ram #(
        .FAST_P_CLOCK_FALLING_CDC(FAST_P_CLOCK_FALLING_CDC),
        .DOUBLE_REPLY_BUFFER(DOUBLE_REPLY_BUFFER),
        .DIRECT_OUTPUT_ENABLE(DIRECT_OUTPUT_ENABLE),.READ_RANGE_ENABLE(READ_RANGE_ENABLE),
        .READ_STREAM_ENABLE(READ_STREAM_ENABLE)
    ) u_mailbox(
        .p_clk(p_clk),.rst_n(rst_n),.p_reset(p_reset),.board_clk(sys_clk_p),
        .board_reset(board_reset),.transport_reset(transport_reset),
        .h2c_valid(h2c_valid),.h2c_addr(h2c_addr),.h2c_length_dw(h2c_length_dw),
        .c2h_valid(c2h_valid),.c2h_addr(c2h_addr),.c2h_length_dw(c2h_length_dw),
        .ram_req_en(ram_req_en),.ram_req_addr(ram_req_addr),.ram_req_len(ram_req_len),
        .native_ram_data(native_ram_data),.native_ram_valid(native_ram_valid),.ram_reply_data(ram_reply_data),
        .request_pending(request_pending),.request_retire(request_retire),
        .request_bank_hold(backend_owned||cancel_wait||range_active),
        .request_read_addr(request_address),.request_read_data(request_data),
        .reply_we(ram_we),.reply_write_addr(ram_address),.reply_write_data(ram_data),
        .reply_read_addr(reply_crc_address),.reply_read_data(reply_data),
        .reply_publish(reply_publish),
        .reply_direct(DIRECT_OUTPUT_ENABLE&&(header_words[1][15:0]==16'd9||is_range)),
        .reply_more(reply_more),
        .reply_payload_bytes(result_bytes),.reply_write_ready(reply_write_ready),.transport_fault(transport_fault)
    );
    always @(posedge sys_clk_p)begin
        request_retire<=0;reply_publish<=0;reply_commit<=0;
        if(board_reset)begin
            state<=IDLE;row_index<=0;crc<=32'hffffffff;watchdog<=0;padding_bad<=0;
            session_active<=0;session_nonce<=0;last_sequence<=0;backend_owned<=0;
            cancel_wait<=0;protocol_failed<=0;backend_protocol_bad<=0;result_error<=0;result_bytes<=0;
            reply_more<=0;range_active<=0;range_admitted<=0;range_base<=0;range_address<=0;
            range_bytes<=0;range_remaining<=0;range_count_remaining<=0;range_chunk_bytes<=0;
            range_chunk_index<=0;range_chunk_count<=0;
            result_arg0<=0;result_arg1<=0;result_arg2<=0;result_arg3<=0;
            for(j=0;j<16;j=j+1)header_words[j]<=0;
        end else if(transport_reset)begin
            session_active<=0;session_nonce<=0;last_sequence<=0;row_index<=0;crc<=32'hffffffff;
            padding_bad<=0;watchdog<=0;
            range_active<=0;range_admitted<=0;reply_more<=0;
            if(backend_owned||cancel_wait||range_active)begin
                cancel_wait<=1;state<=CANCEL;
                if(backend_idle)begin backend_owned<=0;cancel_wait<=0;request_retire<=1;end
            end else begin state<=IDLE;request_retire<=1;end
        end else begin
            case(state)
                IDLE:if(request_pending&&reply_write_ready)begin state<=Q_PRIME;row_index<=0;crc<=32'hffffffff;padding_bad<=0;end
                Q_PRIME:state<=Q_STREAM;
                Q_STREAM:begin
                    crc<=next_crc;
                    if(row_index<2)for(j=0;j<8;j=j+1)header_words[row_index*8+j]<=request_data[j*32+:32];
                    for(j=0;j<32;j=j+1)
                        if(row_index>=2&&({row_index,5'b0}+j)>=64+header_words[7]&&request_data[j*8+:8]!=0)padding_bad<=1;
                    if(row_index==0&&request_data[31:0]!==request_magic)state<=DROP;
                    else if(row_index==95)state<=CHECK;else row_index<=row_index+1'b1;
                end
                CHECK:begin
                    result_bytes<=0;result_arg0<=0;result_arg1<=0;result_arg2<=0;result_arg3<=0;
                    row_index<=0;watchdog<=0;backend_protocol_bad<=0;
                    range_active<=0;range_admitted<=0;reply_more<=0;
                    if(!packet_fields_valid)begin
                        result_error<=E_PACKET;protocol_failed<=1;session_active<=0;
                    end else if(sequence_ok!==1'b1)begin result_error<=E_SEQUENCE;protocol_failed<=1;session_active<=0;end
                    else if(is_range&&!range_request_valid)begin
                        result_error<=E_PACKET;protocol_failed<=1;session_active<=0;
                    end else begin
                        result_error<=0;last_sequence<=request_sequence;
                        if(is_range)begin
                            range_active<=1;range_admitted<=0;range_base<=header_words[8];
                            range_address<=header_words[8];range_bytes<=header_words[10][15:0];
                            range_remaining<=header_words[10][15:0];range_count_remaining<=header_words[10][15:0];
                            range_chunk_bytes<=header_words[10]>=3008?14'd3008:header_words[10][13:0];
                            range_chunk_index<=0;range_chunk_count<=0;
                        end
                    end
                    state<=is_range&&range_request_valid&&sequence_ok===1'b1&&
                        packet_fields_valid?RANGE_COUNT:CLEAR;
                end
                CLEAR:if(row_index==95)begin row_index<=0;state<=result_error==0?ISSUE:HEADERS;end else row_index<=row_index+1'b1;
                ISSUE:begin
                    if(transport_fault||memory_fault||backend_failed||watchdog>=TIMEOUT_CYCLES-1)begin
                        result_error<=transport_fault?E_TRANSPORT:(memory_fault||backend_failed?E_MEMORY:E_NOTREADY);
                        result_bytes<=0;session_active<=0;state<=CLEAR;row_index<=2;
                    end else if(cmd_ready)begin backend_owned<=1;state<=BACKEND;end
                    else watchdog<=watchdog+1'b1;
                end
                BACKEND:begin
                    if(reply_we&&reply_addr>93)begin protocol_failed<=1;backend_protocol_bad<=1;end
                    if(done_valid)begin
                        backend_owned<=0;result_error<=transport_fault?E_TRANSPORT:(backend_failed?E_MEMORY:done_error);
                        result_bytes<=done_error==0&&!transport_fault&&!backend_failed&&done_payload_bytes<=3008?done_payload_bytes:0;
                        result_arg0<=done_arg0;result_arg1<=done_arg1;result_arg2<=done_arg2;result_arg3<=done_arg3;
                        if(done_payload_bytes>3008||backend_protocol_bad||(reply_we&&reply_addr>93))begin result_error<=E_PACKET;protocol_failed<=1;end
                        if(done_error!=0||transport_fault||backend_failed||done_payload_bytes>3008||backend_protocol_bad||(reply_we&&reply_addr>93))begin
                            result_bytes<=0;
                            session_active<=0;state<=CLEAR;row_index<=2;
                        end else if(range_active&&!range_admitted)begin
                            if(done_payload_bytes!=0||done_arg0!={16'd0,range_bytes}||
                               done_arg1!=0||done_arg2!=0||done_arg3!=0)begin
                                result_error<=E_PACKET;result_bytes<=0;protocol_failed<=1;
                                session_active<=0;state<=CLEAR;row_index<=2;
                            end else begin
                                range_admitted<=1;watchdog<=0;state<=ISSUE;
                            end
                        end else begin
                            if(range_active&&done_payload_bytes!=range_chunk_bytes)begin
                                result_error<=E_PACKET;result_bytes<=0;protocol_failed<=1;
                                session_active<=0;state<=CLEAR;row_index<=2;
                            end else begin
                            if(is_open)begin session_active<=1;session_nonce<=request_nonce;last_sequence<=request_sequence;end
                            else if(header_words[1][15:0]==2)session_active<=0;
                            state<=HEADERS;row_index<=0;
                            end
                        end
                    end
                end
                HEADERS:if(row_index==1)begin row_index<=0;crc<=32'hffffffff;state<=R_PRIME;end else row_index<=1;
                R_PRIME:state<=R_STREAM;
                R_STREAM:begin
                    crc<=next_crc;
                    if(row_index==95)state<=CRC_WRITE;else row_index<=row_index+1'b1;
                end
                CRC_WRITE:state<=PUBLISH;
                PUBLISH:if(transport_fault&&result_error==0)begin result_error<=E_TRANSPORT;result_bytes<=0;session_active<=0;row_index<=2;state<=CLEAR;end
                    else begin
                        reply_publish<=1;
                        reply_more<=result_error==0&&range_active&&range_admitted&&range_more;
                        if(result_error==0&&range_active&&range_admitted&&range_more)begin
                            range_address<=range_address+{18'd0,range_chunk_bytes};
                            range_remaining<=range_next_remaining[15:0];
                            range_chunk_bytes<=range_next_remaining>=3008?14'd3008:range_next_remaining[13:0];
                            range_chunk_index<=range_chunk_index+1'b1;
                            watchdog<=0;state<=PUBLISH_WAIT;
                        end else begin
                            request_retire<=1;range_active<=0;range_admitted<=0;state<=RETIRE;
                        end
                        // Start speculation only after the complete successful
                        // READ reply, including its CRC, has been committed.
                        reply_commit<=result_error==0&&(header_words[1][15:0]==16'd4||
                            (DIRECT_OUTPUT_ENABLE&&header_words[1][15:0]==16'd9));
                    end
                RANGE_COUNT:begin
                    range_chunk_count<=range_chunk_count+1'b1;
                    if(range_count_remaining<=3008)begin row_index<=0;state<=CLEAR;end
                    else range_count_remaining<=range_count_remaining-16'd3008;
                end
                // Observe acceptance of reply_publish before honoring READY
                // again. A prior READY level cannot release the published bank.
                PUBLISH_WAIT:begin
                    if(!reply_write_ready)begin watchdog<=0;state<=RANGE_WAIT;end
                    else if(watchdog>=TIMEOUT_CYCLES-1)begin
                        protocol_failed<=1;session_active<=0;cancel_wait<=1;state<=CANCEL;
                    end else watchdog<=watchdog+1'b1;
                end
                RANGE_WAIT:begin
                    // The host may retain its current HEADER/DATA/FENCE bank.
                    // Keep ownership through that credit stall. The host's
                    // range deadline and quarantine bound its operation.
                    if(transport_fault||memory_fault||backend_failed)begin
                        result_error<=transport_fault?E_TRANSPORT:E_MEMORY;
                        result_bytes<=0;session_active<=0;
                    end
                    if(reply_write_ready)begin
                        row_index<=0;watchdog<=0;result_bytes<=0;
                        result_arg0<=0;result_arg1<=0;result_arg2<=0;result_arg3<=0;
                        state<=CLEAR;
                    end
                end
                RETIRE:if(!request_pending)state<=IDLE;
                DROP:begin request_retire<=1;state<=RETIRE;end
                CANCEL:if(backend_idle)begin
                    backend_owned<=0;cancel_wait<=0;range_active<=0;range_admitted<=0;
                    request_retire<=1;state<=RETIRE;
                end
                default:begin protocol_failed<=1;session_active<=0;state<=CANCEL;cancel_wait<=1;end
            endcase
        end
    end
endmodule
