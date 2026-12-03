// Opt-in3072-byte v3 mailbox at the preserved native RAM data boundary.
// No request, VALID, WAIT, hard-IP reset or credit signal is driven here.
// First C2H after H2C is unchanged loopback; later pulls may read an immutable
// reply. Fixed half-row timing/DWORD order is qualified in sim/pcie_ram+tx.
module taau_read_batch_mailbox_ram #(
    parameter integer FAST_P_CLOCK_FALLING_CDC = 0,
    parameter integer DOUBLE_REPLY_BUFFER = 0,
    parameter integer DIRECT_OUTPUT_ENABLE = 0,
    parameter integer READ_RANGE_ENABLE = 0,
    parameter integer READ_STREAM_ENABLE = 0
)(
    input wire p_clk,rst_n,p_reset,board_clk,board_reset,transport_reset,
    input wire h2c_valid,input wire [63:0] h2c_addr,input wire [31:0] h2c_length_dw,
    input wire c2h_valid,input wire [63:0] c2h_addr,input wire [31:0] c2h_length_dw,
    input wire ram_req_en,input wire [63:0] ram_req_addr,input wire [11:0] ram_req_len,
    input wire [255:0] native_ram_data,input wire native_ram_valid,
    output wire [255:0] ram_reply_data,
    output wire request_pending,input wire request_retire,request_bank_hold,
    input wire [7:0] request_read_addr,output wire [255:0] request_read_data,
    input wire reply_we,input wire [7:0] reply_write_addr,input wire [255:0] reply_write_data,
    input wire [7:0] reply_read_addr,output wire [255:0] reply_read_data,
    input wire reply_publish,
    input wire reply_direct,input wire reply_more,input wire [13:0] reply_payload_bytes,
    output wire reply_write_ready,output wire transport_fault
);
    reg request_toggle=0;
    reg request_ack,reply_toggle;
    (* ASYNC_REG="TRUE" *) reg request_m1,request_m2,ack_p1=0,ack_p2=0,reply_p1,reply_p2;
    reg reply_seen,reply_available;
    reg reply_drained;
    (* ASYNC_REG="TRUE" *) reg drained_m1,drained_m2;
    wire reply_drained_published;
    wire reply_write_bank=DOUBLE_REPLY_BUFFER?!reply_toggle:1'b0;
    wire reply_available_bank=DOUBLE_REPLY_BUFFER?reply_p2:1'b0;
    reg serve_bank;
    // This small bundled publication remains stable in its bank until the
    // synchronized drained toggle returns. The data bank and metadata share
    // one owner. No live backend fields cross into an active native pull.
    reg [15:0] reply_metadata[0:1];
    reg available_direct,available_more,raw_more;
    reg [13:0] available_payload_bytes;
    reg raw_request_pending,raw_held,raw_fence_pending;
    reg raw_bank;
    reg [13:0] raw_payload_bytes;
    reg [8:0] raw_payload_row;
    reg raw_second_piece;
    reg raw_header_transaction,raw_payload_transaction,raw_fence_transaction;
    reg [8:0] transaction_rows,reply_row_offset;
    // c2h_valid observes the native command FIFO write, not its dequeue.
    // Two small metadata slots retain DATA2 and FENCE while DATA1 is served.
    // Native PCIe still owns the descriptors and its actual TX completion.
    reg [95:0] raw_descriptor_queue[0:1];
    reg raw_queue_write,raw_queue_read;
    reg [1:0] raw_queue_count;
    assign reply_write_ready=!DOUBLE_REPLY_BUFFER||(drained_m2==reply_toggle);
    // PERST may end while the board clock is stopped. Keep old publications
    // invisible until the board has reset its toggle and released transport
    // reset, followed by a local synchronizer release. Request-bank ownership
    // has its separate preserved reset/retirement contract.
    wire reply_epoch_ready,reply_epoch_reset;
    generate if(DOUBLE_REPLY_BUFFER)begin: gen_reply_epoch
        (* ASYNC_REG="TRUE" *) reg [1:0] release_p=0;
        always @(posedge p_clk or negedge rst_n or posedge p_reset or posedge transport_reset)begin
            if(!rst_n||p_reset||transport_reset)release_p<=0;
            else release_p<={release_p[0],1'b1};
        end
        assign reply_epoch_ready=release_p[1];
    end else begin: gen_legacy_reply_epoch
        assign reply_epoch_ready=1'b1;
    end endgenerate
    assign reply_epoch_reset=p_reset||!reply_epoch_ready;
    reg fault_p;
    (* ASYNC_REG="TRUE" *) reg fault_m1,fault_m2;
    wire request_published, fault_published;
    wire ack_synchronized, reply_synchronized;
    // The production clock profile has a100MHz PCIe clock and a50MHz board
    // clock. Retiming only these crossing boundaries to the fast falling edge
    // separates their data transitions from board rising edges. Transaction
    // state and native RAM phases continue on the PCIe rising edge.
    generate if(FAST_P_CLOCK_FALLING_CDC)begin: gen_falling_control
        (* syn_preserve=1 *) reg request_falling = 0;
        (* syn_preserve=1 *) reg fault_falling;
        (* syn_preserve=1 *) reg drained_falling;
        (* ASYNC_REG="TRUE" *) reg ack_falling_second = 0, reply_falling_second;
        always @(negedge p_clk or negedge rst_n)begin
            if(!rst_n)request_falling <= 0;
            else request_falling <= request_toggle;
        end
        always @(negedge p_clk or negedge rst_n or posedge p_reset)begin
            if(!rst_n||p_reset)fault_falling <= 0;
            else fault_falling <= fault_p;
        end
        always @(negedge p_clk or negedge rst_n or posedge reply_epoch_reset)begin
            if(!rst_n||reply_epoch_reset)drained_falling <= 0;
            else drained_falling <= reply_drained;
        end
        assign request_published = request_falling;
        assign fault_published = fault_falling;
        assign reply_drained_published = drained_falling;
        assign ack_synchronized = ack_falling_second;
        assign reply_synchronized = reply_falling_second;
        // Both synchronizer stages use falling edges, retaining one complete
        // fast-clock period for resolution before the rising-edge handoff.
        always @(negedge p_clk or negedge rst_n)begin
            if(!rst_n)begin
                ack_p1 <= 0;
                ack_falling_second <= 0;
            end else begin
                ack_p1 <= request_ack;
                ack_falling_second <= ack_p1;
            end
        end
        always @(negedge p_clk or negedge rst_n or posedge reply_epoch_reset)begin
            if(!rst_n||reply_epoch_reset)begin
                reply_p1 <= 0;
                reply_falling_second <= 0;
            end else begin
                reply_p1 <= reply_toggle;
                reply_falling_second <= reply_p1;
            end
        end
    end else begin: gen_rising_control
        assign request_published = request_toggle;
        assign fault_published = fault_p;
        assign reply_drained_published = reply_drained;
        assign ack_synchronized = ack_p1;
        assign reply_synchronized = reply_p1;
        always @(posedge p_clk or negedge rst_n)begin
            if(!rst_n)ack_p1 <= 0;
            else ack_p1 <= request_ack;
        end
        always @(posedge p_clk or negedge rst_n or posedge reply_epoch_reset)begin
            if(!rst_n||reply_epoch_reset)reply_p1 <= 0;
            else reply_p1 <= reply_toggle;
        end
    end endgenerate
    assign transport_fault=fault_m2;
    assign request_pending=!board_reset&&!transport_reset&&(request_m2!=request_ack);
    always @(posedge board_clk)begin
        if(board_reset)begin
            request_m1<=0;request_m2<=0;request_ack<=0;reply_toggle<=0;
            drained_m1<=0;drained_m2<=0;
            fault_m1<=0;fault_m2<=0;
            reply_metadata[0]<=0;reply_metadata[1]<=0;
        end else begin
            request_m1<=request_published;request_m2<=request_m1;
            drained_m1<=reply_drained_published;drained_m2<=drained_m1;
            fault_m1<=fault_published;fault_m2<=fault_m1;
            if(transport_reset)begin
                if(!request_bank_hold)request_ack<=request_m2;
                reply_toggle<=0;drained_m1<=0;drained_m2<=0;
            end
            else begin
                if(request_retire&&!request_bank_hold)request_ack<=request_m2;
                if(reply_publish&&reply_write_ready)begin
                    reply_metadata[reply_write_bank]<={READ_RANGE_ENABLE&&reply_more,reply_direct,reply_payload_bytes};
                    reply_toggle<=!reply_toggle;
                end
            end
        end
    end
    reg ingest_pending,capture_transaction,transaction_active,serve_reply;
    reg [63:0] transaction_base;
    // Accepted descriptors and pulls are32-byte aligned, and the complete
    //3072-byte packet stays within its16KiB alias window. Only this ten-bit
    // row cursor changes on a pull; row512 represents the exact window end.
    // Keep the full address comparison, including the carry into the stable
    // upper address and the original modulo64-bit wrap at the address limit.
    reg [9:0] next_pull_row;
    wire [49:0] next_pull_high=transaction_base[63:14]+{{49{1'b0}},next_pull_row[9]};
    wire [63:0] next_pull_address={next_pull_high,next_pull_row[8:0],5'b0};
    reg [13:0] source_alias;
    reg [8:0] captured_rows,total_rows,pull_start;
    // Bit n records whether another n-row pull fits the packet budget. A pull
    // consumes capacity on its first private active cycle using the already
    // registered pull_rows. Every request during that cycle is rejected by
    // pull_active, and the mask is ready before another pull can be admitted.
    // Keeping all97 bits preserves exact capacity through cumulative pulls.
    reg [96:0] capacity_admission;
    reg pull_active_d1;
    wire pull_length_valid = !(ram_req_len < 8 || ram_req_len > 256 || ram_req_len[2:0] != 0);
    wire pull_rows_fit = DIRECT_OUTPUT_ENABLE ?
        ({1'b0,total_rows}+{4'd0,ram_req_len[8:3]}<={1'b0,transaction_rows}) :
        capacity_admission[ram_req_len[8:3]];
    reg [5:0] pull_rows,pull_phase;
    reg pull_active;
    localparam integer REGISTER_PULL_ADMISSION=READ_STREAM_ENABLE&&DIRECT_OUTPUT_ENABLE;
    reg pull_pending;
    reg [63:0] pending_pull_address;
    reg [11:0] pending_pull_length;
    reg [9:0] pending_pull_row;
    wire capture_pull=REGISTER_PULL_ADMISSION&&ram_req_en&&transaction_active&&!pull_active&&!pull_pending;
    wire [49:0] pending_pull_high=transaction_base[63:14]+{{49{1'b0}},pending_pull_row[9]};
    wire [63:0] pending_expected_address={pending_pull_high,pending_pull_row[8:0],5'b0};
    wire pending_length_valid=!(pending_pull_length<8||pending_pull_length>256||pending_pull_length[2:0]!=0);
    wire pending_rows_fit={1'b0,total_rows}+{4'd0,pending_pull_length[8:3]}<={1'b0,transaction_rows};
    reg h2c_was_valid,c2h_was_valid;
    reg valid_d1,valid_d2;
    reg [127:0] previous_low;
    wire [255:0] reply_current;
    reg [255:0] reply_previous;
    wire [14:0] h_end={1'b0,h2c_addr[13:0]}+15'd3072;
    wire [14:0] c_end={1'b0,c2h_addr[13:0]}+15'd3072;
    wire raw_header_descriptor=c2h_length_dw==16&&c2h_addr[11:0]==12'd1024&&
        c2h_addr[13:0]==source_alias;
    wire raw_queue_eligible=!raw_fence_transaction&&(raw_held||raw_fence_pending||raw_payload_transaction);
    wire pull_overlap=ram_req_en&&transaction_active&&pull_active;
    wire pull_owner_conflict=transaction_active&&
        ((h2c_valid&&!h2c_was_valid)||
         (c2h_valid&&!c2h_was_valid&&
          (ingest_pending||reply_available||raw_request_pending||raw_held||raw_fence_pending)&&
          !raw_queue_eligible)||
         (capture_transaction&&valid_d2&&captured_rows>=96));
    wire transaction_finishing=pull_active&&pull_phase==pull_rows+2&&total_rows==transaction_rows&&
        (!REGISTER_PULL_ADMISSION||(!pull_overlap&&!pull_owner_conflict));
    wire raw_enqueue=DIRECT_OUTPUT_ENABLE&&!fault_p&&c2h_valid&&!c2h_was_valid&&
        transaction_active&&raw_queue_eligible&&!(transaction_finishing&&raw_queue_count==0);
    wire raw_dequeue=DIRECT_OUTPUT_ENABLE&&!fault_p&&transaction_finishing&&raw_queue_count!=0;
    wire raw_bypass=DIRECT_OUTPUT_ENABLE&&!fault_p&&transaction_finishing&&raw_queue_count==0&&
        c2h_valid&&!c2h_was_valid&&raw_queue_eligible;
    wire [13:0] raw_current_bytes={transaction_rows,5'd0};
    wire raw_after_last=raw_payload_transaction&&raw_payload_bytes==raw_current_bytes;
    wire [13:0] raw_after_bytes=raw_payload_transaction&&!raw_after_last ?
        raw_payload_bytes-raw_current_bytes:raw_payload_bytes;
    wire [8:0] raw_after_row=raw_payload_transaction&&!raw_after_last ?
        raw_payload_row+transaction_rows:raw_payload_row;
    wire raw_after_second=raw_second_piece||(raw_payload_transaction&&!raw_after_last);
    // Peek at the queued head independently of the finishing event. The only
    // consumer is guarded by raw_dequeue||raw_bypass, where a nonempty queue
    // selects exactly the same head. Keep finishing off the descriptor data
    // mux so it cannot precede page/length validation in the feedback path.
    wire [95:0] raw_next_descriptor=raw_queue_count!=0 ? raw_descriptor_queue[raw_queue_read] :
        {c2h_addr,c2h_length_dw};
    // Existing same-edge rejections also veto a staged pull. Native queuing
    // remains independent of the immutable request sampled for validation.
    wire pending_pull_conflict=pull_owner_conflict||(raw_enqueue&&raw_queue_count==2&&!raw_dequeue);
    wire hold_failed_pull=REGISTER_PULL_ADMISSION&&(fault_p||pull_overlap||pending_pull_conflict);
    wire raw_retire_safe=!fault_p&&raw_queue_count==0&&
        !(c2h_valid&&!c2h_was_valid)&&!(h2c_valid&&!h2c_was_valid)&&!ram_req_en;
    task automatic start_raw_descriptor(input [63:0] host_address,input [31:0] length_dw,
        input fence_phase,input [13:0] remaining,input [8:0] payload_row,input second_piece);
        reg [7:0] page_rows;
        reg [8:0] piece_rows;
        reg host_overflow,valid;
        begin
            // Both payload operands must be32-byte aligned below. Keep the
            // page split in rows so low address bits cannot feed a14-bit
            // subtract/compare/mux before the declared-length check.
            page_rows=8'd128-{1'b0,host_address[11:5]};
            piece_rows=remaining[13:5]<{1'b0,page_rows}?remaining[13:5]:{1'b0,page_rows};
            // The top page overflows only when the piece reaches its end.
            // The full host address and all malformed/alignment checks stay
            // significant even though the page arithmetic uses row units.
            host_overflow=(&host_address[63:12])&&piece_rows=={1'b0,page_rows};
            valid=fence_phase ?
                (length_dw==16&&host_address[11:0]==1024&&host_address[13:0]==source_alias) :
                (remaining>=32&&remaining<=3008&&remaining[4:0]==0&&host_address[4:0]==0&&
                 length_dw=={20'd0,piece_rows,3'b0}&&!host_overflow&&
                 (!second_piece||piece_rows==remaining[13:5]));
            if(!valid)fault_p<=1;
            else begin
                transaction_active<=1;capture_transaction<=0;serve_reply<=!fault_p;serve_bank<=raw_bank;
                // Validation above establishes the exact declared length.
                // Use that immutable tuple directly for the new row budget.
                transaction_rows<=length_dw[11:3];
                reply_row_offset<=fence_phase?9'd0:payload_row;
                raw_header_transaction<=0;raw_payload_transaction<=!fence_phase;raw_fence_transaction<=fence_phase;
                transaction_base<=host_address;next_pull_row<={1'b0,host_address[13:5]};
                total_rows<=0;
            end
        end
    endtask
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
    wire capture_write=transaction_active&&capture_transaction&&valid_d2&&captured_rows<9'd96;
    // Read phase0's row on the validation edge. Entering phase1 after that
    // edge preserves the native E2 first half-row and its complete tail.
    wire reply_read_enable=(REGISTER_PULL_ADMISSION&&pull_pending)||
        (pull_active&&(pull_phase==0||(pull_phase>=2&&pull_phase<pull_rows+1)));
    wire [8:0] reply_row=(REGISTER_PULL_ADMISSION&&pull_pending)||pull_phase==0 ?
        pull_start:pull_start+{3'b0,pull_phase}-9'd1;
    wire [255:0] captured_word=native_cpu_order(reconstructed);
    wire reply_storage_write=reply_we&&reply_write_ready;
    genvar lane;
    generate for(lane=0;lane<8;lane=lane+1)begin: packet_lane
        taau_native_sdpb32 request_storage(
            .write_clk(p_clk),.write_enable(capture_write),.write_address({1'b0,captured_rows[7:0]}),
            .write_data(captured_word[32*lane+:32]),
            .read_clk(board_clk),.read_enable(1'b1),.read_address({1'b0,request_read_addr}),
            .read_data(request_read_data[32*lane+:32])
        );
        taau_native_sdpb32 reply_storage(
            .write_clk(board_clk),.write_enable(reply_storage_write),
            .write_address({reply_write_bank,reply_write_addr}),.write_data(reply_write_data[32*lane+:32]),
            .read_clk(p_clk),.read_enable(reply_read_enable),.read_address({serve_bank,reply_row[7:0]}),
            .read_data(reply_current[32*lane+:32])
        );
        // Independent coherent CRC read port; never invent a third RAM port.
        taau_native_sdpb32 reply_crc_storage(
            .write_clk(board_clk),.write_enable(reply_storage_write),.write_address({reply_write_bank,reply_write_addr}),
            .write_data(reply_write_data[32*lane+:32]),
            .read_clk(board_clk),.read_enable(1'b1),.read_address({reply_write_bank,reply_read_addr}),
            .read_data(reply_read_data[32*lane+:32])
        );
    end endgenerate
    // Decode the next half-row phase beside the phase register. The native
    // consumer retains its exact cycle schedule, while its wide payload mux
    // sees registered enables instead of a phase/length comparison cone.
    reg reply_low_valid,reply_high_valid;
    always @(posedge p_clk or negedge rst_n or posedge p_reset)begin
        if(!rst_n||p_reset)begin
            reply_low_valid<=0;reply_high_valid<=0;
        end else if(!pull_active||pull_phase==pull_rows+2)begin
            reply_low_valid<=0;reply_high_valid<=0;
        end else begin
            // Preserve even legacy unknown-length pulls whose phase can wrap
            // at63. Both half masks are zero again at the following phase0.
            reply_low_valid<=pull_phase>=1&&pull_phase<pull_rows+1&&pull_phase!=6'd63;
            reply_high_valid<=pull_phase>=2&&pull_phase<=pull_rows+1&&pull_phase!=6'd63;
        end
    end
    reg [255:0] substituted;
    always @*begin
        substituted=0;
        if(reply_low_valid)substituted[127:0]=~current_native[255:128];
        if(reply_high_valid)substituted[255:128]=~previous_native[127:0];
    end
    // A faulted direct transaction must not emit a fresh matching fence.
    // Already served bytes remain owned until reset/quarantine resolution.
    assign ram_reply_data=serve_reply&&!(DIRECT_OUTPUT_ENABLE&&fault_p)?substituted:native_ram_data;
    // SDPB's synchronous output is the original current-row cache. The
    // previous half retains its exact old phase, including the final tail.
    always @(posedge p_clk)begin
        if(reply_low_valid)reply_previous<=reply_current;
    end
    // Idle clocks prepare the full packet budget before C2H admission. The
    // synchronous mask depends only on local registered transaction/pull
    // state, keeping descriptor validation and asynchronous reset off its CE.
    always @(posedge p_clk)begin
        if(!transaction_active)capacity_admission<={97{1'b1}};
        else if(pull_active&&!pull_active_d1)
            capacity_admission<=capacity_admission>>pull_rows;
    end
    // These opaque fields are overwritten before pending can be observed.
    // Transaction base, row budget and served bank remain owned and stable.
    always @(posedge p_clk)if(capture_pull)begin
        pending_pull_address<=ram_req_addr;
        pending_pull_length<=ram_req_len;
        pending_pull_row<=next_pull_row;
    end
    // This private request-bank cursor is meaningful only during capture.
    // Clear it while the transaction or capture is inactive, including the
    // descriptor admission edge. Descriptor validation cannot gate its CE.
    // The final write still sees row95 before capture_transaction is released.
    always @(posedge p_clk or negedge rst_n or posedge p_reset)begin
        if(!rst_n||p_reset)captured_rows<=0;
        else if(!transaction_active||!capture_transaction)captured_rows<=0;
        else if(transaction_active&&capture_transaction&&valid_d2&&captured_rows<9'd96)
            captured_rows<=captured_rows+1'b1;
    end
    // Native PERST resets transaction pacing, not ownership of a packet still
    // read by a board-side DDR burst. The acknowledged toggle is released only
    // after the frontend/backend reports idle; this prevents request-bank reuse.
    always @(posedge p_clk or negedge rst_n)begin
        if(!rst_n)begin request_toggle<=0;ack_p2<=0;end
        else begin
            ack_p2<=ack_synchronized;
            if(!p_reset&&capture_write&&captured_rows==95&&!fault_p)
                request_toggle<=!request_toggle;
        end
    end
    always @(posedge p_clk or negedge rst_n or posedge p_reset)begin
        if(!rst_n||p_reset)begin
            reply_p2<=0;reply_seen<=0;reply_drained<=0;serve_bank<=0;
            reply_available<=0;fault_p<=0;ingest_pending<=0;capture_transaction<=0;
            available_direct<=0;available_more<=0;raw_more<=0;available_payload_bytes<=0;raw_request_pending<=0;raw_held<=0;raw_fence_pending<=0;
            raw_bank<=0;raw_payload_bytes<=0;raw_payload_row<=0;
            raw_second_piece<=0;raw_queue_write<=0;raw_queue_read<=0;raw_queue_count<=0;
            raw_header_transaction<=0;raw_payload_transaction<=0;raw_fence_transaction<=0;
            transaction_rows<=96;reply_row_offset<=0;
            transaction_active<=0;serve_reply<=0;transaction_base<=0;next_pull_row<=0;source_alias<=0;
            total_rows<=0;pull_rows<=0;pull_phase<=0;pull_start<=0;pull_active<=0;
            pull_pending<=0;
            pull_active_d1<=0;
            valid_d1<=0;valid_d2<=0;previous_low<=0;
            h2c_was_valid<=0;c2h_was_valid<=0;
        end else begin
            h2c_was_valid<=h2c_valid;c2h_was_valid<=c2h_valid;
            if(DIRECT_OUTPUT_ENABLE)begin
                if(raw_enqueue)begin
                    if(raw_queue_count==2&&!raw_dequeue)fault_p<=1;
                    else begin
                        raw_descriptor_queue[raw_queue_write]<={c2h_addr,c2h_length_dw};
                        raw_queue_write<=!raw_queue_write;
                    end
                end
                if(raw_dequeue)raw_queue_read<=!raw_queue_read;
                case({raw_enqueue&&(raw_queue_count!=2||raw_dequeue),raw_dequeue})
                    2'b10:raw_queue_count<=raw_queue_count+1'b1;
                    2'b01:raw_queue_count<=raw_queue_count-1'b1;
                    default:begin end
                endcase
            end
            // Track activity independently of admission so each accepted pull
            // consumes capacity once, including pathological phase wraps.
            pull_active_d1<=pull_active;
            // A publication makes the opposite bank the next draft. Release
            // that draft only after every half-row of the prior served bank
            // has drained. The latched serve_bank never follows a publication.
            if(!reply_epoch_ready)begin
                reply_p2<=0;reply_seen<=0;reply_available<=0;reply_drained<=0;
            end else begin
                reply_p2<=reply_synchronized;
                if(!transaction_active&&!(DIRECT_OUTPUT_ENABLE&&(raw_request_pending||raw_held||raw_fence_pending))&&
                   (!REGISTER_PULL_ADMISSION||!fault_p))reply_drained<=reply_p2;
                if(reply_p2!=reply_seen)begin
                    reply_seen<=reply_p2;reply_available<=1;
                    available_direct<=DIRECT_OUTPUT_ENABLE&&reply_metadata[reply_available_bank][14];
                    available_more<=READ_RANGE_ENABLE&&reply_metadata[reply_available_bank][15];
                    available_payload_bytes<=reply_metadata[reply_available_bank][13:0];
                end
            end
            valid_d1<=native_ram_valid;valid_d2<=valid_d1;previous_low<=native_ram_data[127:0];
            // The pending phase supplies the original synchronous phase0
            // read. Acceptance on its next edge catches up at active phase1.
            if(capture_pull)begin
                pull_pending<=1;
                pull_rows<=ram_req_len[8:3];
                pull_start<=total_rows+reply_row_offset;
                next_pull_row<=next_pull_row+{4'b0,ram_req_len[8:3]};
            end
            if(h2c_valid&&!h2c_was_valid)begin
                // Other legacy DMA sizes remain plain native loopback traffic.
                // Only the serialized fixed-size mailbox pair claims this bank.
                reply_available<=0;reply_seen<=reply_p2;
                if(DIRECT_OUTPUT_ENABLE&&(raw_request_pending||raw_held||raw_fence_pending))fault_p<=1;
                else raw_request_pending<=0;
                if(h2c_length_dw==768&&h2c_addr[11:0]==12'd1024&&h_end<=16384)begin
                    if(ingest_pending||transaction_active||request_toggle!=ack_p2)fault_p<=1;
                    else begin ingest_pending<=1;source_alias<=h2c_addr[13:0];end
                end else if(ingest_pending||transaction_active)fault_p<=1;
            end
            if(c2h_valid&&!c2h_was_valid&&(ingest_pending||reply_available||
                (DIRECT_OUTPUT_ENABLE&&(raw_request_pending||raw_held||raw_fence_pending))))begin
                if(transaction_active)begin
                    if(!(DIRECT_OUTPUT_ENABLE&&raw_queue_eligible))fault_p<=1;
                end else if(DIRECT_OUTPUT_ENABLE&&(raw_fence_pending||raw_held))begin
                    start_raw_descriptor(c2h_addr,c2h_length_dw,raw_fence_pending,
                        raw_payload_bytes,raw_payload_row,raw_second_piece);
                end else if(DIRECT_OUTPUT_ENABLE&&raw_request_pending&&!ingest_pending)begin
                    if(!raw_header_descriptor||(reply_available&&!available_direct))fault_p<=1;
                    else begin
                        transaction_active<=1;capture_transaction<=0;serve_reply<=reply_available&&!fault_p;
                        serve_bank<=reply_available_bank;transaction_rows<=2;reply_row_offset<=0;
                        raw_header_transaction<=1;raw_payload_transaction<=0;raw_fence_transaction<=0;
                        transaction_base<=c2h_addr;next_pull_row<={1'b0,c2h_addr[13:5]};total_rows<=0;
                        if(reply_available)begin
                            raw_bank<=reply_available_bank;raw_payload_bytes<=available_payload_bytes;
                            raw_more<=available_more;
                            raw_payload_row<=2;
                            raw_second_piece<=0;
                            raw_held<=available_payload_bytes!=0;reply_available<=0;
                        end
                    end
                end else if(c2h_length_dw!=768||c2h_addr[11:0]!=12'd1024||c_end>16384||c2h_addr[13:0]!=source_alias)fault_p<=1;
                else begin
                    transaction_active<=1;capture_transaction<=ingest_pending;serve_reply<=reply_available&&!ingest_pending&&!fault_p;
                    serve_bank<=reply_available_bank;
                    transaction_rows<=96;reply_row_offset<=0;raw_header_transaction<=0;raw_payload_transaction<=0;raw_fence_transaction<=0;
                    transaction_base<=c2h_addr;next_pull_row<={1'b0,c2h_addr[13:5]};total_rows<=0;
                end
            end
            if(REGISTER_PULL_ADMISSION)begin
                if(pull_pending)begin
                    pull_pending<=0;
                    if(fault_p||ram_req_en||pending_pull_conflict||!transaction_active||
                       pending_pull_address!=pending_expected_address||!pending_length_valid||!pending_rows_fit)
                        fault_p<=1;
                    else begin
                        pull_active<=1;pull_phase<=1;
                        total_rows<=total_rows+pending_pull_length[8:3];
                    end
                end else if(ram_req_en&&transaction_active&&pull_active)fault_p<=1;
            end else if(ram_req_en&&transaction_active)begin
                if(pull_active||ram_req_addr!=next_pull_address||!pull_length_valid||!pull_rows_fit)fault_p<=1;
                else begin
                    pull_active<=1;pull_phase<=0;pull_start<=total_rows+reply_row_offset;
                    total_rows<=total_rows+ram_req_len[8:3];
                    pull_rows<=ram_req_len[8:3];
                    next_pull_row<=next_pull_row+{4'b0,ram_req_len[8:3]};
                end
            end
            // Failed v6 ownership stays quarantined through the final tail.
            // Same-edge collisions cannot pop its queued descriptor or turn
            // an error into an idle-bank acknowledgement.
            if(pull_active&&!hold_failed_pull)begin
                if(pull_phase==pull_rows+2)begin
                    pull_active<=0;
                    if(total_rows==transaction_rows)begin
                        transaction_active<=0;serve_reply<=0;
                        if(DIRECT_OUTPUT_ENABLE&&raw_payload_transaction)begin
                            // The native source has served DATA. Retain its
                            // bank until a following ordered control-header
                            // C2H is also served. The host witnesses that fresh
                            // write before publishing the DMA-BUF.
                            if(raw_payload_bytes=={transaction_rows,5'd0})begin
                                raw_held<=0;raw_fence_pending<=1;
                            end else begin
                                raw_payload_bytes<=raw_payload_bytes-{transaction_rows,5'd0};
                                raw_payload_row<=raw_payload_row+transaction_rows;
                                raw_second_piece<=1;
                            end
                        end else if(DIRECT_OUTPUT_ENABLE&&raw_fence_transaction)begin
                            if(raw_retire_safe)begin
                                raw_fence_pending<=0;raw_request_pending<=READ_RANGE_ENABLE&&raw_more;
                                raw_more<=0;reply_drained<=reply_p2;
                            end else fault_p<=1;
                        end else if(DIRECT_OUTPUT_ENABLE&&raw_header_transaction&&serve_reply&&raw_payload_bytes==0)begin
                            if(raw_retire_safe)begin raw_request_pending<=0;reply_drained<=reply_p2;end
                            else fault_p<=1;
                        end
                        if(raw_dequeue||raw_bypass)begin
                            if(raw_fence_transaction||
                                (raw_header_transaction&&(!serve_reply||raw_payload_bytes==0))||
                                ((raw_fence_pending||raw_after_last)&&(raw_queue_count>1||raw_enqueue)))fault_p<=1;
                            else start_raw_descriptor(raw_next_descriptor[95:32],raw_next_descriptor[31:0],
                                raw_fence_pending||raw_after_last,raw_after_bytes,raw_after_row,raw_after_second);
                        end
                    end
                end else pull_phase<=pull_phase+1'b1;
            end
            if(transaction_active&&capture_transaction&&valid_d2)begin
                if(captured_rows>=96)fault_p<=1;
                else begin
                    if(DIRECT_OUTPUT_ENABLE&&captured_rows==0)
                        raw_request_pending<=captured_word[31:0]==(READ_STREAM_ENABLE?32'h36514d54:READ_RANGE_ENABLE?32'h35514d54:32'h34514d54)&&
                            captured_word[63:48]==(READ_STREAM_ENABLE?16'd6:READ_RANGE_ENABLE?16'd5:16'd4)&&
                            (captured_word[47:32]==16'd9||(READ_RANGE_ENABLE&&captured_word[47:32]==16'd10));
                    if(captured_rows==95)begin

                        ingest_pending<=0;capture_transaction<=0;
                    end
                end
            end
        end
    end
endmodule
