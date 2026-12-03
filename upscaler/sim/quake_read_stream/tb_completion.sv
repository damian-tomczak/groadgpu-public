`timescale 1ns/1ps
module tb_native_h2c_completion;
    reg clk=0,clock_running=1,rst=1;
    always #5 if(clock_running)clk=~clk;
    reg command_valid=0,request_valid=0,rx_sop=0;
    reg [31:0] command_words=0;
    reg [10:0] request_words=0;
    reg [7:0] request_tag=0,rx_valid=0;
    reg [6:0] command_lower_address=0;
    reg [15:0] requester_id=16'h0300;
    reg [255:0] rx_data=0;
    reg native_queue_empty=1,native_pool_empty=1;
    wire safe_idle,fault;
    wire negative_parameter_idle,negative_parameter_fault;
    wire zero_parameter_idle,zero_parameter_fault;
    integer cases=0,checks=0;
    reg publish_on_final=0;
    reg [7:0] final_tag=0;
    reg [10:0] final_words=0;
    reg [6:0] final_lower=0;
    reg [6:0] published_lower=0;
    taau_native_h2c_completion dut(.diagnostic(),.*);
    taau_native_h2c_completion #(.MAX_COMMAND_WORDS(-1)) negative_parameter(
        .diagnostic(),.safe_idle(negative_parameter_idle),.fault(negative_parameter_fault),.*);
    taau_native_h2c_completion #(.MAX_COMMAND_WORDS(0)) zero_parameter(
        .diagnostic(),.safe_idle(zero_parameter_idle),.fault(zero_parameter_fault),.*);

    task tick(input integer count);
        repeat(count)@(negedge clk);
    endtask
    task check(input logic condition,input string message);
        begin
            checks=checks+1;
            if(condition!==1'b1)$fatal(1,"%s case%0d checks%0d",message,cases,checks);
        end
    endtask
    task reset_case(input string name);
        begin
            cases=cases+1;$display("H2C_COMPLETION_CASE %s",name);
            rst=1;command_valid=0;request_valid=0;rx_valid=0;rx_sop=0;rx_data=0;
            native_queue_empty=1;native_pool_empty=1;requester_id=16'h0300;
            command_lower_address=0;
            published_lower=0;
            publish_on_final=0;tick(3);rst=0;tick(2);
            check(safe_idle&&!fault,"reset must release empty status");
        end
    endtask
    task command(input integer words,input integer lower=0);
        begin
            command_words=words;command_lower_address=lower;published_lower=lower;command_valid=1;#1;
            check(!safe_idle,"command must mask status before acceptance edge");
            tick(1);command_valid=0;
        end
    endtask
    task publication(input integer words,input integer tag,input integer lower);
        begin
            check(published_lower==lower,"fixture publication must follow contiguous command address");
            published_lower=lower+(words*4);
            request_words=words;request_tag=tag;
            request_valid=1;tick(1);request_valid=0;
        end
    endtask
    task beat(input bit sop,input reg [7:0] valid,input reg [255:0] data);
        begin rx_sop=sop;rx_valid=valid;rx_data=data;tick(1);rx_valid=0;rx_sop=0;end
    endtask
    function automatic [255:0] header(input integer words,input integer bytes_left,
        input integer tag,input integer lower,input integer defect);
        reg [31:0] first,second,third;
        begin
            first=32'h4a000000|(words&1023);second=bytes_left&4095;
            third=32'h03000000|((tag&255)<<8)|(lower&127);
            case(defect)
                1:first=32'h4b000000|(words&1023);
                2:third=third^32'h00010000;
                3:second=second|32'h00001000;
                4:first=first|32'h00004000;
                5:first=first|32'h00008000;
                6:first=32'h4a000000|((words+1)&1023);
                7:second=(bytes_left+4)&4095;
                8:third=(third&32'hffffff80)|((lower+4)&127);
                9:third=third^32'h00004000;
                12:second=second|32'h00002000;
                13:third=third|32'h00000080;
                default:begin end
            endcase
            header=0;header[255:224]=first;header[223:192]=second;header[191:160]=third;
        end
    endfunction
    task packet(input integer words,input integer bytes_left,input integer tag,
        input integer lower,input integer defect,input integer gap);
        integer first_word,position;
        reg [7:0] valid;
        reg [255:0] data;
        begin
            for(first_word=0;first_word<words+3;first_word=first_word+8)begin
                valid=0;data=first_word==0?header(words,bytes_left,tag,lower,defect):256'd0;
                for(integer lane=0;lane<8;lane=lane+1)begin
                    position=first_word+lane;
                    if(position<words+3)begin
                        valid[7-lane]=1;
                        if(position>=3)data[255-lane*32-:32]=32'h93000000+position;
                    end
                end
                if(defect==10&&first_word+8>=words+3)valid=8'hf0;
                if(defect==11&&first_word==0)valid=8'hfa;
                if(publish_on_final&&first_word+8>=words+3)begin
                    request_valid=1;request_words=final_words;request_tag=final_tag;
                    check(published_lower==final_lower,"same-cycle publication uses next contiguous lower address");
                    published_lower=final_lower+(final_words*4);
                end
                beat(first_word==0,valid,data);
                request_valid=0;
                if(gap!=0&&first_word+8<words+3)begin
                    rx_sop=1;tick(gap);rx_sop=0;
                    check(!fault&&!safe_idle,"in-packet empty cycles must preserve ownership");
                end
            end
            publish_on_final=0;
        end
    endtask
    task release_check;
        begin
            check(!fault&&!safe_idle,"must wait for actual RAM tail");
            tick(4);check(!safe_idle&&!fault,"one ingress and three quiet edges cannot expose RAM tail");
            tick(1);check(safe_idle&&!fault,"one ingress and four quiet edges release status");
        end
    endtask
    task fault_check;
        begin
            tick(1);
            check(fault&&!safe_idle,"malformed ownership must fault closed");
            rx_valid=0;rx_sop=0;request_valid=0;command_valid=0;tick(5);
            command_words=8;command_valid=1;tick(1);command_valid=0;
            check(fault&&!safe_idle,"fault must remain sticky despite a new command");
        end
    endtask

    initial begin
        tick(2);
        reset_case("nonpositive_MAX_COMMAND_WORDS_rejects_command");
        command(8);
        check(negative_parameter_fault&&!negative_parameter_idle&&
              zero_parameter_fault&&!zero_parameter_idle&&!fault,
              "nonpositive parameter must reject command while default configuration accepts it");
        reset_case("normal32B_and_repeated_commands");
        command(8);publication(8,1,0);packet(8,32,1,0,0,0);release_check();
        command(8,64);publication(8,1,64);packet(8,32,1,64,0,0);release_check();

        reset_case("reordered_requests_and_fragmented_lower_wrap");
        command(40,96);publication(32,2,96);publication(8,3,96);
        packet(8,32,3,96,0,0);packet(8,128,2,96,0,0);
        packet(16,96,2,0,0,0);packet(8,32,2,64,0,0);release_check();

        reset_case("fifth_owner_after_header_credit_return");
        command(40);
        for(integer tag=0;tag<4;tag=tag+1)publication(8,tag,(tag*32)&127);
        beat(1,8'hff,header(8,32,0,0,0));
        publication(8,4,0);tick(1);check(!fault&&dut.slot_valid==5'b11111,"streaming owner needs fifth slot");
        beat(0,8'he0,0);
        for(integer tag=1;tag<5;tag=tag+1)packet(8,32,tag,(tag*32)&127,0,0);
        release_check();

        reset_case("five_full_slots_final_payload_same_tag_republication");
        command(48);
        for(integer tag=0;tag<5;tag=tag+1)publication(8,tag,(tag*32)&127);
        publish_on_final=1;final_tag=0;final_words=8;final_lower=32;
        packet(8,32,0,0,0,0);check(!fault&&dut.slot_valid==5'b11111,"final payload may retire and republish same tag");
        for(integer tag=4;tag>=1;tag=tag-1)packet(8,32,tag,(tag*32)&127,0,0);
        packet(8,32,0,32,0,0);release_check();

        reset_case("command_and_first_publication_same_edge");
        command_words=8;command_valid=1;request_words=8;request_tag=9;
        command_lower_address=0;request_valid=1;tick(1);command_valid=0;request_valid=0;
        packet(8,32,9,0,0,0);release_check();

        reset_case("raw_and_staged_unowned_request_mask_idle");
        request_valid=1;request_words=8;request_tag=1;#1;
        check(!safe_idle&&!fault,"raw foreign request masks status before its capture edge");
        tick(1);request_valid=0;#1;
        check(!safe_idle&&!fault&&dut.request_valid_stage,"staged foreign request masks status before fault is registered");
        command_words=8;command_valid=1;tick(1);command_valid=0;
        fault_check();

        reset_case("raw_and_staged_unowned_RX_mask_idle");
        rx_valid=8'hff;rx_sop=1;rx_data=header(8,32,1,0,0);#1;
        check(!safe_idle&&!fault,"raw foreign RX masks status before capture");
        tick(1);rx_valid=0;rx_sop=0;#1;
        check(!safe_idle&&!fault&&dut.ingress_unowned,"unowned RX remains quarantined in ingress stage");
        command_words=8;command_valid=1;tick(1);command_valid=0;
        fault_check();

        reset_case("late_raw_event_cannot_release_old_owner");
        command(8);publication(8,1,0);packet(8,32,1,0,0,0);
        tick(4);check(dut.drain_cycles==3&&!safe_idle,"fixture reaches last quiet tail edge");
        request_valid=1;request_words=8;request_tag=2;
        tick(1);request_valid=0;
        check(dut.pending&&!safe_idle&&!fault,"raw token must retain old owner while waiting for validation");
        fault_check();

        reset_case("reset_flushes_unvalidated_ingress");
        command(8);publication(8,1,0);
        check(dut.request_valid_stage&&!safe_idle,"captured request awaits validation");
        rst=1;tick(1);rst=0;tick(1);
        check(safe_idle&&!fault&&!dut.request_valid_stage&&dut.rx_valid_stage==0,
              "reset discards ingress and ownership together");

        reset_case("clock_stall_preserves_ingress_metadata");
        command(8);publication(8,27,0);
        clock_running=0;request_words=32;request_tag=42;#100;
        check(!safe_idle&&!fault&&dut.request_valid_stage&&
              dut.request_words_stage==8&&dut.request_tag_stage==27,
              "clock stall retains original accepted witness");
        clock_running=1;tick(1);
        check(!fault&&dut.slot_valid[0]&&dut.slot_tag[0]==27&&dut.slot_remaining[0]==8,
              "resumed clock consumes immutable staged metadata once");
        packet(8,32,27,0,0,0);release_check();

        reset_case("maximum_CplD_Length0_ByteCount0_long_gaps");
        command(1024);publication(1024,7,0);packet(1024,4096,7,0,0,4);release_check();

        reset_case("complete4096DW_command");
        command(4096);
        for(integer tag=0;tag<4;tag=tag+1)publication(1024,tag,0);
        for(integer tag=3;tag>=0;tag=tag-1)packet(1024,4096,tag,0,0,0);
        release_check();

        reset_case("NP_credit_never_issued_and_between_requests");
        command(16);tick(6000);check(!fault&&!safe_idle,"empty native FIFOs must not complete unissued command");
        publication(8,1,0);packet(8,32,1,0,0,0);tick(20);
        check(!fault&&!safe_idle,"partial published budget must not complete command");
        publication(8,2,32);packet(8,32,2,32,0,0);release_check();

        reset_case("native_status_holds_tail_and_idle_SOP_is_dontcare");
        rx_sop=1;tick(3);check(safe_idle&&!fault,"idle SOP must be ignored");rx_sop=0;
        command(8);publication(8,1,0);packet(8,32,1,0,0,0);
        native_pool_empty=0;tick(20);check(!safe_idle&&!fault,"native pool must also empty");
        native_pool_empty=1;native_queue_empty=0;tick(20);
        check(!safe_idle&&!fault,"native command queue must also empty");
        native_queue_empty=1;rx_sop=1;tick(3);check(!safe_idle,"tail remains masked");
        tick(1);check(safe_idle&&!fault,"idle SOP does not impede tail release");rx_sop=0;

        reset_case("truncated_payload_holds_busy_until_reset");
        command(16);publication(16,1,0);beat(1,8'hff,header(16,64,1,0,0));
        tick(100);check(!fault&&!safe_idle,"truncated packet must not advertise completion");
        clock_running=0;#100;check(!safe_idle&&!fault,"stopped clock cannot complete missing data");
        rst=1;#100;check(!safe_idle,"reset masks status even while clock stopped");
        clock_running=1;tick(3);rst=0;tick(1);check(safe_idle&&!fault,"clock restart and reset release stale ownership");

        for(integer defect=1;defect<=13;defect=defect+1)begin
            reset_case($sformatf("malformed_completion_%0d",defect));
            command(8);publication(8,1,0);packet(8,32,1,0,defect,0);fault_check();
        end
        reset_case("nested_SOP_after_truncation");
        command(16);publication(16,1,0);beat(1,8'hff,header(16,64,1,0,0));
        beat(1,8'hff,header(16,64,1,0,0));fault_check();

        reset_case("extra_payload_after_complete_packet");
        command(8);publication(8,1,0);packet(8,32,1,0,0,0);beat(0,8'h80,0);fault_check();
        reset_case("duplicate_completion_owner");
        command(8);publication(8,1,0);packet(8,32,1,0,0,0);packet(8,32,1,0,0,0);fault_check();
        reset_case("stray_request_without_command");publication(8,1,0);fault_check();
        reset_case("request_over_command_budget");command(8);publication(16,1,0);fault_check();
        reset_case("duplicate_outstanding_tag");command(16);publication(8,1,0);publication(8,1,32);fault_check();
        reset_case("sixth_unretired_request");command(48);
        for(integer tag=0;tag<6;tag=tag+1)publication(8,tag,(tag*32)&127);fault_check();
        reset_case("zero_request_length");command(8);publication(0,1,0);fault_check();
        reset_case("second_command_while_pending");command(8);command(8);fault_check();
        reset_case("zero_command_length");command(0);fault_check();
        reset_case("over_limit_command_length");command(4097);fault_check();
        reset_case("foreign_RX_without_command");packet(8,32,1,0,0,0);fault_check();
        $display("NATIVE_H2C_COMPLETION_PASS cases=%0d checks=%0d",cases,checks);$finish;
    end
endmodule
