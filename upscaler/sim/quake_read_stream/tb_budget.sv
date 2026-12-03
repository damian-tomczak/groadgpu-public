`timescale 1ns/1ps
// White-box combinational regression. The lifecycle bench owns clocked packets.
module tb_native_h2c_budget;
    reg clk=0,rst=1;
    reg command_valid=0,request_valid=0,rx_sop=0;
    reg [31:0] command_words=0;
    reg [6:0] command_lower_address=0;
    reg [10:0] request_words=0;
    reg [7:0] request_tag=0,rx_valid=0;
    reg [15:0] requester_id=16'h0300;
    reg [255:0] rx_data=0;
    reg native_queue_empty=1,native_pool_empty=1;
    wire safe_idle,fault;
    integer cases=0,checks=0,arithmetic_vectors=0,mask_vectors=0,rx_vectors=0;
    integer broad_budgets[0:10];
    integer boundary_received[0:16];
    reg [12:0] unknown_received,unknown_budget;
    reg [3:0] unknown_payload;
    reg function_result;
    taau_native_h2c_completion dut(.diagnostic(),.*);

    task begin_case(input string name);
        begin
            cases=cases+1;
            $display("H2C_BUDGET_CASE %s",name);
        end
    endtask

    task check(input logic condition,input string message);
        begin
            checks=checks+1;
            if(condition!==1'b1)$fatal(1,"%s case=%0d checks=%0d",message,cases,checks);
        end
    endtask

    function automatic [7:0] prefix_mask(input integer words);
        prefix_mask=words==0?8'h00:(8'hff<<(8-words));
    endfunction

    function automatic bit legal_mask(input integer mask);
        case(mask)
            0,128,192,224,240,248,252,254,255:legal_mask=1;
            default:legal_mask=0;
        endcase
    endfunction

    function automatic integer population(input integer mask);
        integer count;
        begin
            count=0;
            for(integer lane=0;lane<8;lane=lane+1)
                if(mask&(1<<lane))count=count+1;
            population=count;
        end
    endfunction

    task check_budget(input integer received,input integer payload,input integer budget);
        reg expected,actual;
        begin
            // Integer reference keeps the carry above the 13-bit input range.
            expected=(received+payload)<=budget;
            actual=dut.rx_budget_allows_payload(received[12:0],payload[3:0],budget[12:0]);
            arithmetic_vectors=arithmetic_vectors+1;
            checks=checks+1;
            if(actual!==expected)
                $fatal(1,"budget received=%0d payload=%0d budget=%0d sum=%0d actual=%b expected=%b",
                       received,payload,budget,received+payload,actual,expected);
        end
    endtask

    task boundary_budgets(input integer received,input integer payload);
        integer sum,budget;
        begin
            sum=received+payload;
            for(integer delta=-1;delta<=1;delta=delta+1)begin
                budget=sum+delta;
                if(budget>=0&&budget<=8191)check_budget(received,payload,budget);
            end
            for(integer index=0;index<11;index=index+1)
                check_budget(received,payload,broad_budgets[index]);
        end
    endtask

    task set_context;
        begin
            // Stop the clock after reset so only actual combinational RX
            // admission is exercised. These assignments are test fixtures.
            dut.pending=1;dut.in_packet=1;
            dut.total_words=8191;dut.issued_words=8191;dut.received_words=0;
            dut.owner_id=16'h0300;dut.slot_valid=5'b00001;
            dut.slot_tag[0]=8'd1;dut.slot_remaining[0]=11'd16;dut.slot_lower[0]=0;
            dut.packet_slot=0;dut.packet_length=16;dut.packet_left=16;
            dut.request_valid_stage=0;dut.rx_sop_stage=0;
            dut.rx_header_stage={32'h4a000010,32'h00000040,32'h03000100};
            dut.rx_valid_stage=0;
            #1;
        end
    endtask

    task check_rx_budget(input integer received,input integer payload,
                         input integer total,input integer issued);
        reg expected_bad;
        begin
            dut.received_words=received;dut.total_words=total;dut.issued_words=issued;
            dut.rx_valid_stage=prefix_mask(payload);
            #1;
            expected_bad=(payload!=0)&&((received+payload)>total||(received+payload)>issued);
            rx_vectors=rx_vectors+1;
            checks=checks+1;
            if(dut.rx_bad!==expected_bad)
                $fatal(1,"RX received=%0d payload=%0d total=%0d issued=%0d actual=%b expected=%b",
                       received,payload,total,issued,dut.rx_bad,expected_bad);
            check(dut.payload_words===payload[3:0],"legal body mask must retain its full payload count");
            check(dut.received_sum===(received+payload),"accumulation must retain the high carry until admission");
        end
    endtask

    initial begin
        #1;clk=1;#1;clk=0;rst=0;#1;
        broad_budgets[0]=0;broad_budgets[1]=1;broad_budgets[2]=7;
        broad_budgets[3]=15;broad_budgets[4]=16;broad_budgets[5]=255;
        broad_budgets[6]=256;broad_budgets[7]=4095;broad_budgets[8]=4096;
        broad_budgets[9]=8190;broad_budgets[10]=8191;
        boundary_received[0]=0;boundary_received[1]=1;boundary_received[2]=7;
        boundary_received[3]=8;boundary_received[4]=14;boundary_received[5]=15;
        boundary_received[6]=16;boundary_received[7]=17;boundary_received[8]=31;
        boundary_received[9]=32;boundary_received[10]=4095;boundary_received[11]=4096;
        boundary_received[12]=8183;boundary_received[13]=8184;boundary_received[14]=8185;
        boundary_received[15]=8190;boundary_received[16]=8191;

        begin_case("exhaustive13bit_received_payload0to8_sum_boundaries_and_broad_budgets");
        for(integer received=0;received<8192;received=received+1)
            for(integer payload=0;payload<=8;payload=payload+1)
                boundary_budgets(received,payload);

        begin_case("full4bit_function_payload9to15_deterministic_received");
        for(integer received=0;received<8192;received=received+17)
            for(integer payload=9;payload<=15;payload=payload+1)
                boundary_budgets(received,payload);
        for(integer payload=9;payload<=15;payload=payload+1)
            boundary_budgets(8191,payload);

        begin_case("all256_masks_in_body_and_header_keep_fault_behavior");
        set_context();
        for(integer header=0;header<2;header=header+1)begin
            dut.in_packet=!header;dut.rx_sop_stage=header;
            for(integer mask=0;mask<256;mask=mask+1)begin
                dut.rx_valid_stage=mask;
                #1;
                mask_vectors=mask_vectors+1;
                check(dut.mask_good===legal_mask(mask),"mask classification differs from prefix contract");
                check(dut.rx_bad===((mask!=0)&&(!legal_mask(mask)||(header&&population(mask)<3))),
                      "invalid mask or short header must retain rejection behavior");
                if(legal_mask(mask))begin
                    check(dut.valid_words===population(mask),"legal mask must decode exact DWORD count");
                    check(dut.payload_words===(header?(population(mask)>=3?population(mask)-3:0):population(mask)),
                          "legal header/body payload count changed");
                end
            end
        end

        begin_case("actual_RX_total_and_issued_budgets_are_independent");
        set_context();
        for(integer index=0;index<17;index=index+1)begin
            for(integer payload=0;payload<=8;payload=payload+1)begin
                for(integer budget_index=0;budget_index<11;budget_index=budget_index+1)begin
                    check_rx_budget(boundary_received[index],payload,broad_budgets[budget_index],8191);
                    check_rx_budget(boundary_received[index],payload,8191,broad_budgets[budget_index]);
                end
                for(integer delta=-1;delta<=1;delta=delta+1)begin
                    if(boundary_received[index]+payload+delta>=0&&boundary_received[index]+payload+delta<=8191)begin
                        check_rx_budget(boundary_received[index],payload,boundary_received[index]+payload+delta,8191);
                        check_rx_budget(boundary_received[index],payload,8191,boundary_received[index]+payload+delta);
                    end
                end
            end
        end

        begin_case("carry16_and_upper_overflow_cannot_wrap_into_acceptance");
        check_budget(15,1,15);check_budget(15,1,16);
        check_budget(15,8,22);check_budget(15,8,23);
        check_budget(4095,1,4095);check_budget(4095,1,4096);
        check_budget(8191,1,8191);check_budget(8191,8,8191);check_budget(8191,15,8191);
        check_rx_budget(8191,8,8191,8191);
        check_rx_budget(4095,1,4096,4095);
        check_rx_budget(4095,1,4095,4096);

        begin_case("unknown_function_inputs_are_never_accepted");
        for(integer bit_index=0;bit_index<13;bit_index=bit_index+1)begin
            unknown_received=0;unknown_received[bit_index]=1'bx;
            function_result=dut.rx_budget_allows_payload(unknown_received,4'd1,13'd8191);
            check(function_result!==1'b1,"unknown received count must fail closed");
            unknown_budget=13'd8191;unknown_budget[bit_index]=1'bx;
            function_result=dut.rx_budget_allows_payload(13'd0,4'd1,unknown_budget);
            check(function_result!==1'b1,"unknown budget must fail closed");
        end
        for(integer bit_index=0;bit_index<4;bit_index=bit_index+1)begin
            unknown_payload=0;unknown_payload[bit_index]=1'bx;
            function_result=dut.rx_budget_allows_payload(13'd0,unknown_payload,13'd8191);
            check(function_result!==1'b1,"unknown payload must fail closed");
        end

        begin_case("unknown_RX_budget_or_nonzero_mask_is_rejected");
        set_context();dut.rx_valid_stage=8'h80;
        for(integer bit_index=0;bit_index<13;bit_index=bit_index+1)begin
            unknown_received=0;unknown_received[bit_index]=1'bx;
            dut.received_words=unknown_received;#1;
            check(dut.rx_bad===1'b1,"unknown received count must reject actual RX");
            dut.received_words=0;
            unknown_budget=13'd8191;unknown_budget[bit_index]=1'bx;
            dut.total_words=unknown_budget;#1;
            check(dut.rx_bad===1'b1,"unknown total budget must reject actual RX");
            dut.total_words=8191;dut.issued_words=unknown_budget;#1;
            check(dut.rx_bad===1'b1,"unknown issued budget must reject actual RX");
            dut.issued_words=8191;
        end
        dut.rx_valid_stage=8'b1xxx_xxxx;#1;
        check(dut.rx_bad===1'b1,"nonzero unknown mask must reject actual RX");
        dut.rx_valid_stage=8'bx100_0000;#1;
        check(dut.rx_bad===1'b1,"unknown high mask bit must not hide known payload");
        dut.rx_valid_stage=8'b1zzz_zzzz;#1;
        check(dut.rx_bad===1'b1,"nonzero high-impedance mask must reject actual RX");
        dut.rx_valid_stage=8'h80;dut.rx_sop_stage=1'bx;#1;
        check(dut.rx_bad===1'b1,"unknown body SOP must retain rejection");

        $display("NATIVE_H2C_BUDGET_PASS cases=%0d checks=%0d arithmetic=%0d masks=%0d rx=%0d",
                 cases,checks,arithmetic_vectors,mask_vectors,rx_vectors);
        $finish;
    end
endmodule
