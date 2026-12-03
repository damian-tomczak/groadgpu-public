`timescale 1ns/1ps
// Passive diagnostic regression. White-box contexts isolate each error leaf.
// Both instances receive the same clocks and inputs throughout every case.
module tb_native_h2c_first_fault;
    reg clk=0,rst=1;
    reg command_valid=0,request_valid=0,rx_sop=0;
    reg [31:0] command_words=0;
    reg [6:0] command_lower_address=0;
    reg [10:0] request_words=0;
    reg [7:0] request_tag=0,rx_valid=0;
    reg [15:0] requester_id=16'h0300;
    reg [255:0] rx_data=0;
    reg native_queue_empty=1,native_pool_empty=1;
    wire safe_idle,fault,disabled_idle,disabled_fault;
    wire [63:0] diagnostic,disabled_diagnostic;
    integer cases=0,checks=0,parity_edges=0;
    reg [23:0] observed_reasons=0;
    reg [63:0] expected_snapshot;

    taau_native_h2c_completion #(.DIAGNOSTICS_ENABLE(1)) dut(.*);
    taau_native_h2c_completion disabled(
        .safe_idle(disabled_idle),.fault(disabled_fault),
        .diagnostic(disabled_diagnostic),.*);

    task check(input logic condition,input string message);
        begin
            checks=checks+1;
            if(condition!==1'b1)
                $fatal(1,"%s case=%0d checks=%0d",message,cases,checks);
        end
    endtask

    task tick;
        begin
            #2;clk=1;#2;clk=0;#1;
            parity_edges=parity_edges+1;
            check(disabled_diagnostic===64'd0,"disabled diagnostic must remain constant zero");
            check({safe_idle,fault}==={disabled_idle,disabled_fault},
                  "diagnostic option must preserve public behavior");
            check({dut.pending,dut.in_packet,dut.total_words,dut.issued_words,
                   dut.received_words,dut.owner_id,dut.next_request_lower,
                   dut.slot_valid,dut.packet_slot,dut.packet_length,
                   dut.packet_left,dut.drain_cycles}===
                  {disabled.pending,disabled.in_packet,disabled.total_words,
                   disabled.issued_words,disabled.received_words,disabled.owner_id,
                   disabled.next_request_lower,disabled.slot_valid,
                   disabled.packet_slot,disabled.packet_length,
                   disabled.packet_left,disabled.drain_cycles},
                  "diagnostic option must preserve functional state");
            for(integer slot=0;slot<5;slot=slot+1)
                check({dut.slot_tag[slot],dut.slot_remaining[slot],dut.slot_lower[slot]}===
                      {disabled.slot_tag[slot],disabled.slot_remaining[slot],disabled.slot_lower[slot]},
                      "diagnostic option must preserve request owners");
        end
    endtask

    task reset_case(input string name);
        begin
            cases=cases+1;$display("H2C_FIRST_FAULT_CASE %s",name);
            rst=1;command_valid=0;request_valid=0;rx_sop=0;rx_valid=0;rx_data=0;
            command_words=0;command_lower_address=0;request_words=0;request_tag=0;
            native_queue_empty=1;native_pool_empty=1;requester_id=16'h0300;
            tick();rst=0;#1;
            check(!fault&&safe_idle&&!diagnostic[63],"reset must clear capture and release idle");
            check(diagnostic[62:57]===6'd0,"live reserved bits must be zero");
        end
    endtask

    task command(input integer words);
        begin
            command_words=words;command_valid=1;tick();command_valid=0;#1;
        end
    endtask

    task publication(input integer words,input integer tag);
        begin
            request_words=words;request_tag=tag;request_valid=1;
            tick();request_valid=0;tick();
        end
    endtask

    task rx_context;
        begin
            // The clock is stopped while both peers receive the same fixture.
            // Header describes eight returned DWORDs for tag 1 at lower 0.
            dut.pending=1;disabled.pending=1;
            dut.in_packet=0;disabled.in_packet=0;
            dut.total_words=32;disabled.total_words=32;
            dut.issued_words=16;disabled.issued_words=16;
            dut.received_words=3;disabled.received_words=3;
            dut.owner_id=16'h0300;disabled.owner_id=16'h0300;
            dut.slot_valid=5'b00001;disabled.slot_valid=5'b00001;
            dut.slot_tag[0]=1;disabled.slot_tag[0]=1;
            dut.slot_remaining[0]=8;disabled.slot_remaining[0]=8;
            dut.slot_lower[0]=0;disabled.slot_lower[0]=0;
            dut.packet_slot=0;disabled.packet_slot=0;
            dut.packet_length=8;disabled.packet_length=8;
            dut.packet_left=8;disabled.packet_left=8;
            dut.rx_valid_stage=8'hff;disabled.rx_valid_stage=8'hff;
            dut.rx_sop_stage=1;disabled.rx_sop_stage=1;
            dut.rx_header_stage={32'h4a000008,32'd32,32'h03000100};
            disabled.rx_header_stage={32'h4a000008,32'd32,32'h03000100};
            #1;
            check(!dut.rx_bad&&!dut.request_bad&&!dut.command_bad,"base RX fixture must be accepted");
        end
    endtask

    task expect_capture(input [23:0] reasons);
        begin
            #1;
            check(!fault&&!diagnostic[63],"capture must wait for the detecting clock edge");
            expected_snapshot={1'b1,dut.slot_valid,dut.rx_header_stage[15:8],
                               dut.received_words,dut.issued_words,reasons};
            tick();
            check(fault&&!safe_idle,"original fault policy must remain fail closed");
            check(diagnostic===expected_snapshot,"capture must preserve exact reasons and pre-update fields");
            observed_reasons=observed_reasons|diagnostic[23:0];
        end
    endtask

    function automatic string reason_name(input integer reason);
        case(reason)
            7:reason_name="RX_context";
            8:reason_name="RX_mask";
            9:reason_name="RX_SOP";
            10:reason_name="RX_header_format";
            11:reason_name="RX_tag_match";
            12:reason_name="RX_requester";
            13:reason_name="RX_header_length";
            14:reason_name="RX_byte_count";
            15:reason_name="RX_lower_address";
            16:reason_name="RX_payload_length";
            17:reason_name="RX_total_budget";
            18:reason_name="RX_issued_budget";
            19:reason_name="RX_packet_index";
            20:reason_name="RX_packet_owner";
            default:reason_name="unknown_fixture";
        endcase
    endfunction

    initial begin
        reset_case("live_idle_pending_owners_budgets_and_native_flags");
        check(diagnostic[49:47]===3'b111,"live idle and native empty flags must be visible");
        command(32);
        check(diagnostic[12:0]===13'd32&&diagnostic[44]&&!diagnostic[63],
              "waiting command must remain a live record");
        publication(8,1);
        check(diagnostic[25:13]===13'd8&&diagnostic[43:39]===5'b00001,
              "published budget and owner mask must be visible");
        native_pool_empty=0;#1;
        check(diagnostic[47]&&!diagnostic[48]&&!diagnostic[49],
              "native queue and native pool must be distinguishable");
        rx_sop=1;rx_valid=8'hff;
        rx_data={32'h4a000008,32'd32,32'h03000100,160'd0};
        tick();rx_sop=0;rx_valid=0;
        check(diagnostic[52]&&!diagnostic[63],"staged RX must remain visible before consumption");
        tick();
        check(diagnostic[38:26]===13'd5&&diagnostic[46]&&!diagnostic[63],
              "received budget and in-packet state must remain live");

        reset_case("command_length_fault_captures_once");
        command_words=0;command_valid=1;
        expect_capture((24'd1<<1)|(24'd1<<23));

        reset_case("command_overlap_old_state_sticky_and_reset");
        command(32);publication(16,1);
        dut.received_words=7;disabled.received_words=7;
        dut.rx_header_stage[15:8]=8'h6a;disabled.rx_header_stage[15:8]=8'h6a;
        command_words=8;command_valid=1;
        expect_capture((24'd1<<0)|(24'd1<<23));
        command_valid=0;request_valid=1;request_words=1024;request_tag=8'hfe;
        rx_valid=8'hff;rx_sop=1;rx_data={96'hffffffffffffffffffffffff,160'd0};
        repeat(4)tick();
        check(diagnostic===expected_snapshot,"later faults and ingress must not replace the first record");
        #100;
        check(diagnostic===expected_snapshot,"stopped clock must retain the first record");
        rst=1;tick();
        check(!diagnostic[63]&&!fault,"reset must clear sticky diagnostic and functional fault together");

        for(integer reason=2;reason<=6;reason=reason+1)begin
            reset_case($sformatf("request_or_orphan_reason_%0d",reason));
            command(256);
            dut.request_valid_stage=1;disabled.request_valid_stage=1;
            dut.request_words_stage=8;disabled.request_words_stage=8;
            dut.request_tag_stage=9;disabled.request_tag_stage=9;
            case(reason)
                2:begin dut.pending=0;disabled.pending=0;end
                3:begin
                    dut.slot_valid=5'b11111;disabled.slot_valid=5'b11111;
                    for(integer slot=0;slot<5;slot=slot+1)begin
                        dut.slot_tag[slot]=slot;disabled.slot_tag[slot]=slot;
                    end
                end
                4:begin
                    dut.slot_valid=1;disabled.slot_valid=1;
                    dut.slot_tag[0]=9;disabled.slot_tag[0]=9;
                end
                5:begin dut.request_words_stage=0;disabled.request_words_stage=0;end
                6:begin
                    dut.request_valid_stage=0;disabled.request_valid_stage=0;
                    dut.ingress_unowned=1;disabled.ingress_unowned=1;
                end
            endcase
            expect_capture((24'd1<<reason)|(reason==6?24'd0:(24'd1<<22)));
        end

        for(integer reason=7;reason<=20;reason=reason+1)begin
            reset_case(reason_name(reason));rx_context();
            case(reason)
                7:begin dut.pending=0;disabled.pending=0;end
                8:begin
                    dut.in_packet=1;disabled.in_packet=1;
                    dut.rx_sop_stage=0;disabled.rx_sop_stage=0;
                    dut.rx_valid_stage=8'hfa;disabled.rx_valid_stage=8'hfa;
                end
                9:begin dut.rx_sop_stage=0;disabled.rx_sop_stage=0;end
                10:begin
                    dut.rx_header_stage[95:88]=8'h4b;
                    disabled.rx_header_stage[95:88]=8'h4b;
                end
                11:begin
                    dut.rx_header_stage[15:8]=8'd2;
                    disabled.rx_header_stage[15:8]=8'd2;
                end
                12:begin
                    dut.rx_header_stage[31:16]=16'h0301;
                    disabled.rx_header_stage[31:16]=16'h0301;
                end
                13:begin
                    dut.rx_header_stage[73:64]=10'd9;
                    disabled.rx_header_stage[73:64]=10'd9;
                end
                14:begin
                    dut.rx_header_stage[43:32]=12'd36;
                    disabled.rx_header_stage[43:32]=12'd36;
                end
                15:begin
                    dut.rx_header_stage[6:0]=7'd4;
                    disabled.rx_header_stage[6:0]=7'd4;
                end
                16:begin
                    dut.packet_left=3;disabled.packet_left=3;
                    dut.in_packet=1;disabled.in_packet=1;
                    dut.rx_sop_stage=0;disabled.rx_sop_stage=0;
                end
                17:begin dut.total_words=7;disabled.total_words=7;end
                18:begin dut.issued_words=7;disabled.issued_words=7;end
                19:begin
                    dut.in_packet=1;disabled.in_packet=1;
                    dut.rx_sop_stage=0;disabled.rx_sop_stage=0;
                    dut.packet_slot=7;disabled.packet_slot=7;
                end
                20:begin
                    dut.in_packet=1;disabled.in_packet=1;
                    dut.rx_sop_stage=0;disabled.rx_sop_stage=0;
                    dut.slot_valid=0;disabled.slot_valid=0;
                end
            endcase
            expect_capture((24'd1<<reason)|(24'd1<<21)|(reason==11?(24'd1<<19):24'd0));
        end
        check(observed_reasons===24'hffffff,"every reason bit must be exercised");
        $display("NATIVE_H2C_FIRST_FAULT_PASS cases=%0d checks=%0d parity_edges=%0d reasons=%h",
                 cases,checks,parity_edges,observed_reasons);
        $finish;
    end
endmodule
