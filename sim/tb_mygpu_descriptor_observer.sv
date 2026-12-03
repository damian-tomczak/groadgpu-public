`timescale 1ns / 1ps

module tb_mygpu_descriptor_observer;
    reg clk=0, resetn=0, enable=0, begin_primitive=0, textured=1;
    reg lookup_event=0, lookup_valid=0, lookup_hit=0;
    reg ar_event=0, raw_r_event=0, response_event=0, commit_event=0;
    reg setup_event=0, commit_refill=1;
    reg [31:0] triangle_index=0;
    reg [11:0] lookup_index=0, lookup_tag=16;
    reg [127:0] lookup_data=128'h1616, raw_rdata=128'h0016;
    reg [127:0] response_data=128'h0017, commit_data=128'h0018;
    wire [767:0] record;
    always #1.25 clk=~clk;
    mygpu_descriptor_observer dut (
        .clk(clk), .resetn(resetn), .enable(enable),
        .begin_primitive(begin_primitive), .triangle_index(triangle_index),
        .textured(textured), .lookup_event(lookup_event),
        .lookup_index(lookup_index), .lookup_tag(lookup_tag),
        .lookup_valid(lookup_valid), .lookup_hit(lookup_hit), .lookup_data(lookup_data),
        .ar_event(ar_event), .araddr(64'hc079b000), .arid(8'd3), .arlen(8'd0), .arsize(3'd4),
        .raw_r_event(raw_r_event), .raw_rdata(raw_rdata), .raw_rid(8'd3),
        .raw_rresp(2'd0), .raw_rlast(1'b1),
        .response_event(response_event), .response_data(response_data),
        .response_id(8'd3), .response_resp(2'd0), .response_last(1'b1),
        .commit_event(commit_event), .commit_refill(commit_refill),
        .commit_index(lookup_index), .commit_data(commit_data),
        .setup_event(setup_event), .record(record)
    );
    task tick;
        @(posedge clk); #0.1; @(negedge clk);
    endtask
    task idle_events;
        begin_primitive=0; lookup_event=0; ar_event=0; raw_r_event=0;
        response_event=0; commit_event=0; setup_event=0;
    endtask
    initial begin
        tick(); resetn=1; enable=1;
        triangle_index=5083; begin_primitive=1; lookup_event=1; lookup_valid=1;
        tick(); idle_events(); ar_event=1;
        tick(); idle_events(); repeat(5) tick(); raw_r_event=1;
        tick(); idle_events(); repeat(3) tick(); response_event=1;
        tick(); idle_events(); commit_event=1;
        tick(); idle_events(); repeat(2) tick(); setup_event=1;
        tick(); idle_events();
        if(record[127:96]!==32'h7f7 || record[63:32]!==32'd5083 ||
           record[31:0]!==32'h31525444 || record[95:80]!==16'd16 ||
           record[79:64]!==16'd0 || record[191:128]!==64'hc079b000 ||
           record[223:192]!==32'h40340003 || record[255:224]!==32'h403 ||
           record[383:256]!==lookup_data || record[511:384]!==raw_rdata ||
           record[639:512]!==response_data || record[767:640]!==commit_data)
            $fatal(1,"observer merged/lost distinct stage data: %h",record);
        // A new untextured primitive must not expose the preceding R/commit.
        triangle_index=5084; begin_primitive=1; textured=0;
        tick(); idle_events(); setup_event=1;
        tick(); idle_events();
        if(record[127:96]!==32'h401 || record[767:128]!==640'd0 || record[95:80]!==16'd0)
            $fatal(1,"observer leaked previous primitive payload");
        // Hit path must retain cache data but no preceding miss transaction.
        triangle_index=5085; textured=1; begin_primitive=1; lookup_event=1;
        lookup_tag=0; lookup_hit=1; commit_refill=0; commit_data=lookup_data;
        tick(); idle_events(); commit_event=1;
        tick(); idle_events(); setup_event=1;
        tick(); idle_events();
        if(record[127:96]!==32'h54f || record[255:128]!==128'd0 ||
           record[639:384]!==256'd0 || record[383:256]!==lookup_data ||
           record[767:640]!==lookup_data)
            $fatal(1,"observer hit path mismatch");
        setup_event=1; tick(); idle_events();
        if(!record[107]) $fatal(1,"duplicate event not recorded");
        enable=0; tick();
        if(record[127:96]!==32'd0 || record[767:128]!==640'd0)
            $fatal(1,"disabled observer valid payload");
        enable=1; resetn=0; tick(); resetn=1;
        begin_primitive=1; lookup_event=1; lookup_valid=0; lookup_hit=0;
        tick(); idle_events();
        if(record[127:96]!==32'h103 || record[383:256]!==128'd0 ||
           record[95:80]!==16'd0)
            $fatal(1,"reset/invalid cache payload exposed");
        $display("PASS descriptor observer: independent stage payloads, miss, hit, untextured, duplicate, disable, reset");
        $finish;
    end
endmodule
