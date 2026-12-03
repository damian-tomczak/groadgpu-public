// Functional1024-byte mailbox at the preserved native RAM data boundary.
// No request, VALID, WAIT, hard-IP reset or credit signal is driven here.
// First C2H after H2C is unchanged loopback; later pulls may read an immutable
// reply. Fixed half-row timing/DWORD order is qualified in sim/pcie_ram+tx.
module taau_native_mailbox_ram(
    input wire p_clk,rst_n,p_reset,board_clk,board_reset,transport_reset,
    input wire h2c_valid,input wire [63:0] h2c_addr,input wire [31:0] h2c_length_dw,
    input wire c2h_valid,input wire [63:0] c2h_addr,input wire [31:0] c2h_length_dw,
    input wire ram_req_en,input wire [63:0] ram_req_addr,input wire [11:0] ram_req_len,
    input wire [255:0] native_ram_data,input wire native_ram_valid,
    output wire [255:0] ram_reply_data,
    output wire request_pending,input wire request_retire,
    input wire [7:0] request_read_addr,output wire [31:0] request_read_data,
    input wire reply_we,input wire [7:0] reply_write_addr,input wire [31:0] reply_write_data,
    input wire [7:0] reply_read_addr,output wire [31:0] reply_read_data,
    input wire reply_publish,output wire transport_fault
);
    reg request_toggle,request_ack,reply_toggle;
    (* ASYNC_REG="TRUE" *) reg request_m1,request_m2,ack_p1,ack_p2,reply_p1,reply_p2;
    reg reply_seen,reply_available;
    reg fault_p;
    (* ASYNC_REG="TRUE" *) reg fault_m1,fault_m2;
    assign transport_fault=fault_m2;
    assign request_pending=!board_reset&&!transport_reset&&(request_m2!=request_ack);
    always @(posedge board_clk)begin
        if(board_reset)begin
            request_m1<=0;request_m2<=0;request_ack<=0;reply_toggle<=0;
            fault_m1<=0;fault_m2<=0;
        end else begin
            request_m1<=request_toggle;request_m2<=request_m1;
            fault_m1<=fault_p;fault_m2<=fault_m1;
            if(transport_reset)begin request_ack<=request_m2;reply_toggle<=0;end
            else begin
                if(request_retire)request_ack<=request_m2;
                if(reply_publish)reply_toggle<=!reply_toggle;
            end
        end
    end
    reg ingest_pending,capture_transaction,transaction_active,serve_reply;
    reg [63:0] transaction_base,next_pull_address;
    reg [13:0] source_alias;
    reg [5:0] captured_rows,total_rows,pull_rows,pull_phase,pull_start;
    reg pull_active;
    reg h2c_was_valid,c2h_was_valid;
    reg valid_d1,valid_d2;
    reg [127:0] previous_low;
    wire [255:0] reply_current;
    reg [255:0] reply_previous;
    wire [13:0] pull_bytes={ram_req_len,2'b0};
    wire [14:0] h_end={1'b0,h2c_addr[13:0]}+15'd1024;
    wire [14:0] c_end={1'b0,c2h_addr[13:0]}+15'd1024;
    // Native TLP DWORDs place the first wire byte at bits31:24, whereas
    // the protocol is CPU little-endian. Reverse DWORD lanes AND bytes:
    // wire544d5131 becomes CPU OPEN magic31514d54. This permutation is its
    // own inverse, so replies use exactly the same conversion before the
    // preserved RC controller's payload complement. Native echo is untouched.
    function automatic [255:0] native_cpu_order(input [255:0] d);
        integer n,b;begin
            for(n=0;n<8;n=n+1)for(b=0;b<4;b=b+1)
                native_cpu_order[n*32+b*8+:8]=d[255-n*32-b*8-:8];
        end
    endfunction
    wire [255:0] reconstructed={previous_low,native_ram_data[255:128]};
    wire [255:0] current_native=native_cpu_order(reply_current);
    wire [255:0] previous_native=native_cpu_order(reply_previous);
    // Bank eight DWORD lanes explicitly; the tool previously expanded both
    // mixed-width inferred arrays into16384FF plus large selection trees.
    wire [255:0] request_words;
    reg [2:0] request_lane;
    always @(posedge board_clk)request_lane<=request_read_addr[2:0];
    assign request_read_data=request_words[32*request_lane+:32];
    wire capture_write=transaction_active&&capture_transaction&&valid_d2&&captured_rows<32;
    wire reply_read_enable=pull_active&&(pull_phase==0||(pull_phase>=2&&pull_phase<pull_rows+1));
    wire [5:0] reply_row=pull_phase==0?pull_start:pull_start+pull_phase-1'b1;
    wire [255:0] captured_word=native_cpu_order(reconstructed);
    genvar lane;
    generate for(lane=0;lane<8;lane=lane+1)begin: packet_lane
        taau_native_sdpb32 request_storage(
            .write_clk(p_clk),.write_enable(capture_write),.write_address({4'b0,captured_rows[4:0]}),
            .write_data(captured_word[32*lane+:32]),
            .read_clk(board_clk),.read_enable(1'b1),.read_address({4'b0,request_read_addr[7:3]}),
            .read_data(request_words[32*lane+:32])
        );
        taau_native_sdpb32 reply_storage(
            .write_clk(board_clk),.write_enable(reply_we&&reply_write_addr[2:0]==lane),
            .write_address({4'b0,reply_write_addr[7:3]}),.write_data(reply_write_data),
            .read_clk(p_clk),.read_enable(reply_read_enable),.read_address({4'b0,reply_row[4:0]}),
            .read_data(reply_current[32*lane+:32])
        );
    end endgenerate
    // CRC has its own coherent one-block replica: every board write updates
    // this and the selected native lane together. Thus board CRC reads and
    // native parallel reads each have a real, independent read port; no
    // simultaneous-read/write priority or undefined third port is invented.
    taau_native_sdpb32 reply_crc_storage(
        .write_clk(board_clk),.write_enable(reply_we),.write_address({1'b0,reply_write_addr}),
        .write_data(reply_write_data),
        .read_clk(board_clk),.read_enable(1'b1),.read_address({1'b0,reply_read_addr}),
        .read_data(reply_read_data)
    );
    reg [255:0] substituted;
    always @*begin
        substituted=0;
        if(pull_active)begin
            if(pull_phase>=2&&pull_phase<pull_rows+2)substituted[127:0]=~current_native[255:128];
            if(pull_phase>=3&&pull_phase<=pull_rows+2)substituted[255:128]=~previous_native[127:0];
        end
    end
    assign ram_reply_data=serve_reply?substituted:native_ram_data;
    // SDPB's synchronous output is the original current-row cache. The
    // previous half retains its exact old phase, including the final tail.
    always @(posedge p_clk)begin
        if(pull_active&&pull_phase>=2&&pull_phase<=pull_rows+1)reply_previous<=reply_current;
    end
    always @(posedge p_clk or negedge rst_n or posedge p_reset)begin
        if(!rst_n||p_reset)begin
            request_toggle<=0;ack_p1<=0;ack_p2<=0;reply_p1<=0;reply_p2<=0;reply_seen<=0;
            reply_available<=0;fault_p<=0;ingest_pending<=0;capture_transaction<=0;
            transaction_active<=0;serve_reply<=0;transaction_base<=0;next_pull_address<=0;source_alias<=0;
            captured_rows<=0;total_rows<=0;pull_rows<=0;pull_phase<=0;pull_start<=0;pull_active<=0;
            valid_d1<=0;valid_d2<=0;previous_low<=0;
            h2c_was_valid<=0;c2h_was_valid<=0;
        end else begin
            h2c_was_valid<=h2c_valid;c2h_was_valid<=c2h_valid;
            ack_p1<=request_ack;ack_p2<=ack_p1;reply_p1<=reply_toggle;reply_p2<=reply_p1;
            valid_d1<=native_ram_valid;valid_d2<=valid_d1;previous_low<=native_ram_data[127:0];
            if(reply_p2!=reply_seen)begin reply_seen<=reply_p2;reply_available<=1;end
            if(h2c_valid&&!h2c_was_valid)begin
                // Other legacy DMA sizes remain plain native loopback traffic.
                // Only the serialized fixed-size mailbox pair claims this bank.
                reply_available<=0;reply_seen<=reply_p2;
                if(h2c_length_dw==256&&h2c_addr[4:0]==0&&h_end<=16384)begin
                    if(ingest_pending||transaction_active||request_toggle!=ack_p2)fault_p<=1;
                    else begin ingest_pending<=1;source_alias<=h2c_addr[13:0];end
                end else if(ingest_pending||transaction_active)fault_p<=1;
            end
            if(c2h_valid&&!c2h_was_valid&&(ingest_pending||reply_available))begin
                if(transaction_active||c2h_length_dw!=256||c2h_addr[4:0]!=0||c_end>16384||c2h_addr[13:0]!=source_alias)fault_p<=1;
                else begin
                    transaction_active<=1;capture_transaction<=ingest_pending;serve_reply<=reply_available&&!ingest_pending&&!fault_p;
                    transaction_base<=c2h_addr;next_pull_address<=c2h_addr;captured_rows<=0;total_rows<=0;
                end
            end
            if(ram_req_en&&transaction_active)begin
                if(pull_active||ram_req_addr!=next_pull_address||ram_req_len<8||ram_req_len>256||ram_req_len[2:0]!=0||{1'b0,total_rows}+{1'b0,ram_req_len[8:3]}>7'd32)fault_p<=1;
                else begin
                    pull_active<=1;pull_phase<=0;pull_rows<=ram_req_len[8:3];pull_start<=total_rows;
                    total_rows<=total_rows+ram_req_len[8:3];next_pull_address<=next_pull_address+pull_bytes;
                end
            end
            if(pull_active)begin
                if(pull_phase==pull_rows+2)begin
                    pull_active<=0;
                    if(total_rows==32)begin transaction_active<=0;serve_reply<=0;end
                end else pull_phase<=pull_phase+1'b1;
            end
            if(transaction_active&&capture_transaction&&valid_d2)begin
                if(captured_rows>=32)fault_p<=1;
                else begin
                    captured_rows<=captured_rows+1'b1;
                    if(captured_rows==31)begin
                        if(!fault_p)request_toggle<=!request_toggle;
                        ingest_pending<=0;capture_transaction<=0;
                    end
                end
            end
        end
    end
endmodule
