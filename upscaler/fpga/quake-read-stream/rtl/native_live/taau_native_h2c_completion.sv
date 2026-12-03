// Native queue/pool IDLE can precede MRd publication or the final RAM write.
// Own one complete H2C command until every published request payload retires.
// The fifth owner covers one streaming CPLD after native header credit returns.
module taau_native_h2c_completion #(
    parameter integer MAX_COMMAND_WORDS = 4096,
    parameter integer DIAGNOSTICS_ENABLE = 0
)(
    input wire clk,rst,
    input wire command_valid,input wire [31:0] command_words,
    input wire [6:0] command_lower_address,
    input wire request_valid,input wire [10:0] request_words,
    input wire [7:0] request_tag,
    input wire [15:0] requester_id,
    input wire rx_sop,input wire [7:0] rx_valid,
    input wire [255:0] rx_data,
    input wire native_queue_empty,native_pool_empty,
    output wire safe_idle,output reg fault,
    output wire [63:0] diagnostic
);
    reg pending,in_packet;
    reg [12:0] total_words,issued_words,received_words;
    reg [15:0] owner_id;
    reg [6:0] next_request_lower;
    reg [4:0] slot_valid;
    reg [7:0] slot_tag[0:4];
    reg [10:0] slot_remaining[0:4];
    reg [6:0] slot_lower[0:4];
    reg [2:0] packet_slot,drain_cycles;
    reg [10:0] packet_length,packet_left;

    // Cut accepted TX metadata and RX validation away from native RAM outputs.
    // Delay both event streams equally, preserving their relative order.
    reg request_valid_stage,rx_sop_stage,ingress_unowned;
    reg [10:0] request_words_stage;
    reg [7:0] request_tag_stage,rx_valid_stage;
    reg [95:0] rx_header_stage;
    wire raw_rx=|rx_valid;
    wire [31:0] dw0=rx_header_stage[95:64];
    wire [31:0] dw1=rx_header_stage[63:32],dw2=rx_header_stage[31:0];
    wire [10:0] header_length=dw0[9:0]==0?11'd1024:{1'b0,dw0[9:0]};
    wire [12:0] header_byte_count=dw1[11:0]==0?13'd4096:{1'b0,dw1[11:0]};
    wire any_rx=|rx_valid_stage;
    wire context_active=pending||command_valid;
    wire [12:0] context_total=command_valid?command_words[12:0]:total_words;
    wire [12:0] context_issued=command_valid?13'd0:issued_words;
    wire [12:0] context_received=command_valid?13'd0:received_words;
    wire [15:0] context_id=command_valid?requester_id:owner_id;
    wire [6:0] context_lower=command_valid?command_lower_address:next_request_lower;
    wire [13:0] issued_sum={1'b0,context_issued}+{3'd0,request_words_stage};
    wire native_empty=(native_queue_empty===1'b1)&&(native_pool_empty===1'b1);
    assign safe_idle=!rst&&!fault&&!command_valid&&!pending&&native_empty&&
        !request_valid&&!request_valid_stage&&!raw_rx&&!any_rx;

    integer lane,match_index,match_count,rx_index,free_index;
    reg [3:0] valid_words,header_payload_words;
    reg mask_good,rx_bad,request_bad,command_bad,duplicate_tag;
    reg request_fault,capture_duplicate_tag;
    reg packet_finishes,owner_retires;
    reg [4:0] capture_tag_matches,capture_header_select,capture_rx_select;
    reg [4:0] capture_retire,capture_available,capture_allocate;
    reg [4:0] header_length_bad,header_byte_count_bad,header_lower_bad;
    wire selected_header_length_bad=|(capture_header_select&header_length_bad);
    wire selected_header_byte_count_bad=|(capture_header_select&header_byte_count_bad);
    wire selected_header_lower_bad=|(capture_header_select&header_lower_bad);
    reg [3:0] payload_words;
    reg [10:0] words_left,completed_length;
    reg [13:0] received_sum;

    function automatic rx_budget_allows_payload(
        input [12:0] received,input [3:0] payload,input [12:0] budget);
        reg [4:0] low_sum;
        reg [9:0] high_received,high_after_carry,high_budget;
        reg low_fits,without_carry_fits,with_carry_fits;
        begin
            low_sum={1'b0,received[3:0]}+{1'b0,payload};
            high_received={1'b0,received[12:4]};
            high_after_carry=high_received+10'd1;
            high_budget={1'b0,budget[12:4]};
            low_fits=low_sum[3:0]<=budget[3:0];
            // Upper comparisons run in parallel with the small increment.
            // Ten upper bits retain overflow beyond the 13-bit budget.
            without_carry_fits=(high_received<high_budget)||
                ((high_received==high_budget)&&low_fits);
            with_carry_fits=(high_after_carry<high_budget)||
                ((high_after_carry==high_budget)&&low_fits);
            // Logical self-equality propagates unknown operands in RTL.
            // These guards are Boolean tautologies for physical 0/1 inputs.
            rx_budget_allows_payload=(low_sum[4]?with_carry_fits:without_carry_fits)&
                (received==received)&(payload==payload)&(budget==budget);
        end
    endfunction

    function automatic request_budget_allows_words(
        input [12:0] issued,input [10:0] request_count,input [12:0] budget);
        reg [5:0] low_sum;
        reg [8:0] high_sum,high_after_carry,high_budget;
        reg low_fits,without_carry_fits,with_carry_fits;
        begin
            low_sum={1'b0,issued[4:0]}+{1'b0,request_count[4:0]};
            high_sum={1'b0,issued[12:5]}+{3'd0,request_count[10:5]};
            high_after_carry=high_sum+9'd1;
            high_budget={1'b0,budget[12:5]};
            low_fits=low_sum[4:0]<=budget[4:0];
            without_carry_fits=(high_sum<high_budget)||
                ((high_sum==high_budget)&&low_fits);
            with_carry_fits=(high_after_carry<high_budget)||
                ((high_after_carry==high_budget)&&low_fits);
            // The ninth upper bit retains overflow above the 13-bit budget.
            // Unknown operands retain fail-closed request admission in RTL.
            request_budget_allows_words=(low_sum[5]?with_carry_fits:without_carry_fits)&
                (issued==issued)&(request_count==request_count)&(budget==budget);
        end
    endfunction

    wire committed_request_fits=request_budget_allows_words(issued_words,request_words_stage,total_words);
    wire fresh_request_fits={2'd0,request_words_stage}<=command_words[12:0];
    reg request_budget_fits;
    always @* begin
        // Keep a raw command-valid transition after the arithmetic. A fresh
        // command has zero issued words, so its branch needs only comparison.
        case(command_valid)
            1'b0:request_budget_fits=committed_request_fits;
            1'b1:request_budget_fits=fresh_request_fits;
            // An unknown selector merges the original context operands.
            // Preserve that four-state result for simulation and diagnostics.
            default:request_budget_fits=issued_sum<={1'b0,context_total};
        endcase
    end

    // Header ownership and bounds depend only on registered metadata. Compare
    // each owner in parallel, then select the highest known matching tag.
    // Keeping this block independent avoids feeding packet classification back
    // through the private capture process into its own header inputs.
    always @* begin
        capture_tag_matches=0;
        for(integer slot=0;slot<5;slot=slot+1)
            if(slot_valid[slot]&&slot_tag[slot]==dw2[15:8])
                capture_tag_matches[slot]=1;
        for(integer slot=0;slot<5;slot=slot+1)begin
            capture_header_select[slot]=capture_tag_matches[slot]&&
                !(|(capture_tag_matches>>(slot+1)));
            header_length_bad[slot]=(header_length<=slot_remaining[slot])!==1'b1;
            header_byte_count_bad[slot]=header_byte_count!=={slot_remaining[slot],2'b00};
            header_lower_bad[slot]=dw2[6:0]!==slot_lower[slot];
        end
    end

    always @* begin
        valid_words=0;header_payload_words=0;mask_good=1;
        // Only prefix masks are legal. Decode both counts without popcount
        // accumulation or a dependent subtraction of the three header DWs.
        case(rx_valid_stage)
            8'h00:valid_words=4'd0;
            8'h80:valid_words=4'd1;
            8'hc0:valid_words=4'd2;
            8'he0:valid_words=4'd3;
            8'hf0:begin valid_words=4'd4;header_payload_words=4'd1;end
            8'hf8:begin valid_words=4'd5;header_payload_words=4'd2;end
            8'hfc:begin valid_words=4'd6;header_payload_words=4'd3;end
            8'hfe:begin valid_words=4'd7;header_payload_words=4'd4;end
            8'hff:begin valid_words=4'd8;header_payload_words=4'd5;end
            default:mask_good=0;
        endcase
        match_index=-1;match_count=0;
        for(integer slot=0;slot<5;slot=slot+1)
            if(capture_tag_matches[slot])begin
                match_index=slot;match_count=match_count+1;
            end
        rx_index=in_packet?{29'd0,packet_slot}:match_index;
        words_left=in_packet?packet_left:header_length;
        completed_length=in_packet?packet_length:header_length;
        payload_words=in_packet?valid_words:header_payload_words;
        received_sum={1'b0,context_received}+{10'd0,payload_words};
        packet_finishes=any_rx&&(payload_words==words_left);
        owner_retires=0;
        rx_bad=0;
        // The native decoder delimits CPLDs by Length and valid DWORDs.
        // SOP is meaningful only with valid data. No EOP sideband is needed.
        if(any_rx)begin
            if(!context_active||!mask_good||(rx_sop_stage!==!in_packet))rx_bad=1;
            if(!in_packet)begin
                if(valid_words<3||match_count!=1||dw0[31:24]!==8'h4a||
                   dw0[15:14]!==2'b00||dw1[15:12]!==4'b0000||dw2[7]!==1'b0||
                   dw2[31:16]!==context_id)rx_bad=1;
                if(selected_header_length_bad||selected_header_byte_count_bad||
                   selected_header_lower_bad)rx_bad=1;
            end
            if(rx_index<0||rx_index>=5)rx_bad=1;
            else if(!slot_valid[rx_index])rx_bad=1;
            if((payload_words<=words_left)!==1'b1||
               rx_budget_allows_payload(context_received,payload_words,context_total)!==1'b1||
               // A matching owner must already exist. A concurrent new MRd
               // cannot provide credit to this returned packet.
               rx_budget_allows_payload(context_received,payload_words,context_issued)!==1'b1)
                rx_bad=1;
            if(!rx_bad&&packet_finishes&&slot_remaining[rx_index]==completed_length)
                owner_retires=1;
        end

        free_index=-1;duplicate_tag=0;
        for(integer slot=0;slot<5;slot=slot+1)begin
            if((!slot_valid[slot]||(owner_retires&&rx_index==slot))&&free_index<0)
                free_index=slot;
            if(slot_valid[slot]&&!(owner_retires&&rx_index==slot)&&slot_tag[slot]==request_tag_stage)
                duplicate_tag=1;
        end
        command_bad=command_valid&&(pending||
            ((command_words>0&&command_words<=MAX_COMMAND_WORDS&&
              MAX_COMMAND_WORDS>0&&MAX_COMMAND_WORDS<=4096)!==1'b1));
        request_bad=request_valid_stage&&(!context_active||free_index<0||duplicate_tag||
            ((request_words_stage>0&&request_words_stage<=1024&&
              request_budget_fits)!==1'b1));
    end

    // Private owner selection stays one-hot through retirement and allocation.
    // Keep the highest matching tag used by match_index for malformed contexts.
    // Normalized decisions also retain the existing four-state rejection rules.
    always @* begin
        capture_rx_select=0;capture_retire=0;capture_available=0;
        for(integer slot=0;slot<5;slot=slot+1)begin
            if(in_packet?(packet_slot==slot):capture_header_select[slot])
                capture_rx_select[slot]=1;
            if(packet_finishes&&capture_rx_select[slot]&&
               slot_remaining[slot]==completed_length)
                capture_retire[slot]=1;
            if(!slot_valid[slot]||capture_retire[slot])
                capture_available[slot]=1;
        end
        // Select the first available owner without encoding and re-decoding
        // a variable array index on the metadata register enables.
        capture_allocate[0]=capture_available[0];
        capture_allocate[1]=capture_available[1]&&!capture_available[0];
        capture_allocate[2]=capture_available[2]&&!(|capture_available[1:0]);
        capture_allocate[3]=capture_available[3]&&!(|capture_available[2:0]);
        capture_allocate[4]=capture_available[4]&&!(|capture_available[3:0]);
        capture_duplicate_tag=0;
        for(integer slot=0;slot<5;slot=slot+1)
            if(slot_valid[slot]&&!capture_retire[slot]&&
               slot_tag[slot]==request_tag_stage)
                capture_duplicate_tag=1;
        // rx_bad independently publishes rejection. For accepted RX events,
        // the local retirement mask equals the validated owner selection.
        request_fault=request_valid_stage&&(!context_active||capture_available==0||
            capture_duplicate_tag||
            ((request_words_stage>0&&request_words_stage<=1024&&
              request_budget_fits)!==1'b1));
    end

    generate if(DIAGNOSTICS_ENABLE)begin:diagnostics_enabled
        reg [23:0] reasons;
        reg [63:0] first_fault;
        // Each reason repeats an existing active functional rejection only.
        // No diagnostic result feeds ownership, status, reset or fault logic.
        always @* begin
            reasons=0;
            if(command_valid)begin
                reasons[0]=pending;
                reasons[1]=((command_words>0&&command_words<=MAX_COMMAND_WORDS&&
                    MAX_COMMAND_WORDS>0&&MAX_COMMAND_WORDS<=4096)!==1'b1);
            end
            if(request_valid_stage)begin
                reasons[2]=!context_active;
                reasons[3]=free_index<0;
                reasons[4]=duplicate_tag;
                reasons[5]=((request_words_stage>0&&request_words_stage<=1024&&
                    request_budget_fits)!==1'b1);
            end
            reasons[6]=ingress_unowned;
            if(any_rx)begin
                reasons[7]=!context_active;
                reasons[8]=!mask_good;
                reasons[9]=(rx_sop_stage!==!in_packet);
                if(!in_packet)begin
                    reasons[10]=(valid_words<3||dw0[31:24]!==8'h4a||
                        dw0[15:14]!==2'b00||dw1[15:12]!==4'b0000||dw2[7]!==1'b0);
                    reasons[11]=match_count!=1;
                    reasons[12]=(dw2[31:16]!==context_id);
                    reasons[13]=selected_header_length_bad;
                    reasons[14]=selected_header_byte_count_bad;
                    reasons[15]=selected_header_lower_bad;
                end
                reasons[16]=((payload_words<=words_left)!==1'b1);
                reasons[17]=(rx_budget_allows_payload(context_received,payload_words,context_total)!==1'b1);
                reasons[18]=(rx_budget_allows_payload(context_received,payload_words,context_issued)!==1'b1);
                reasons[19]=(rx_index<0||rx_index>=5);
                if(!reasons[19])reasons[20]=!slot_valid[rx_index];
            end
            reasons[21]=rx_bad;reasons[22]=request_bad;reasons[23]=command_bad;
        end
        always @(posedge clk)begin
            if(rst)first_fault<=0;
            else if(!first_fault[63]&&!fault&&
                    (command_bad||request_bad||rx_bad||ingress_unowned))begin
                // Nonblocking capture retains the pre-edge state, even when
                // private storage samples this rejected event. Public fault
                // quarantines those speculative updates on the same edge.
                // The RX tag is meaningful as a header only at !in_packet.
                first_fault<={1'b1,slot_valid,dw2[15:8],received_words,issued_words,reasons};
            end
        end
        assign diagnostic=first_fault[63]?first_fault:
            {1'b0,6'd0,drain_cycles,ingress_unowned,any_rx,request_valid_stage,
             command_valid,safe_idle,native_pool_empty,native_queue_empty,
             in_packet,fault,pending,slot_valid,received_words,issued_words,total_words};
    end else begin:diagnostics_disabled
        assign diagnostic=64'd0;
    end endgenerate

    always @(posedge clk)begin
        if(rst)begin
            pending<=0;in_packet<=0;fault<=0;
            request_valid_stage<=0;request_words_stage<=0;request_tag_stage<=0;
            rx_valid_stage<=0;rx_sop_stage<=0;rx_header_stage<=0;ingress_unowned<=0;
            total_words<=0;issued_words<=0;received_words<=0;owner_id<=0;next_request_lower<=0;
            slot_valid<=0;packet_slot<=0;packet_length<=0;packet_left<=0;drain_cycles<=0;
            for(lane=0;lane<5;lane=lane+1)begin
                slot_tag[lane]<=0;slot_remaining[lane]<=0;slot_lower[lane]<=0;
            end
        end else begin
            request_valid_stage<=request_valid;
            request_words_stage<=request_words;request_tag_stage<=request_tag;
            rx_valid_stage<=rx_valid;rx_sop_stage<=rx_sop;
            rx_header_stage<=rx_data[255:160];
            // A later command cannot acquire an event captured while idle.
            ingress_unowned<=(request_valid||raw_rx)&&!(pending||command_valid);
            if(!fault)begin
                if(command_bad||request_fault||rx_bad||ingress_unowned)fault<=1;
                // These fields have no publication path after the same edge
                // latches fault. On accepted events, local capture choices are
                // identical to the validated choices used for fault reporting.
                if(command_valid)begin
                    pending<=1;total_words<=command_words[12:0];owner_id<=requester_id;
                    next_request_lower<=command_lower_address;
                    issued_words<=0;received_words<=0;drain_cycles<=0;
                end
                if(any_rx)begin
                    received_words<=received_sum[12:0];drain_cycles<=0;
                    in_packet<=!packet_finishes;
                    if(!in_packet)begin
                        packet_slot<=rx_index;packet_length<=header_length;
                    end
                    packet_left<=words_left-{7'd0,payload_words};
                    for(lane=0;lane<5;lane=lane+1)
                        if(packet_finishes&&capture_rx_select[lane])begin
                            if(capture_retire[lane])slot_valid[lane]<=0;
                            else begin
                                slot_remaining[lane]<=slot_remaining[lane]-completed_length;
                                slot_lower[lane]<=slot_lower[lane]+{completed_length[4:0],2'b00};
                            end
                        end
                end
                // Allocate after retirement so final-payload/tag reuse has
                // one new owner, even when the fifth slot was previously full.
                if(request_valid_stage)begin
                    issued_words<=issued_sum[12:0];drain_cycles<=0;
                    for(lane=0;lane<5;lane=lane+1)
                        if(capture_allocate[lane])begin
                            slot_valid[lane]<=1;
                            slot_tag[lane]<=request_tag_stage;
                            slot_remaining[lane]<=request_words_stage;
                            // Native requests publish ascending contiguous spans.
                            slot_lower[lane]<=context_lower;
                        end
                    next_request_lower<=context_lower+{request_words_stage[4:0],2'b00};
                end
                if(pending&&!command_valid&&!any_rx&&!request_valid_stage&&
                   !raw_rx&&!request_valid)begin
                    if(issued_words==total_words&&received_words==total_words&&
                       slot_valid==0&&!in_packet&&native_empty)begin
                        // Frozen native SDPB commits at raw RX edge +3.
                        // Four clean edges after staged RX release at +5.
                        if(drain_cycles==3)begin pending<=0;drain_cycles<=0;end
                        else drain_cycles<=drain_cycles+1'b1;
                    end else drain_cycles<=0;
                end
            end
        end
    end
endmodule
