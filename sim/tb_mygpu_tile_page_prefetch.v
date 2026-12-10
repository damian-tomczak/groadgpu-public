`timescale 1ns / 1ps

module tb_mygpu_tile_page_prefetch;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    reg enable = 1'b1;
    reg [63:0] list_base_addr = 64'h0000_0000_9000_0000;
    reg [31:0] first_page_index = 32'd5;
    reg advance_page = 1'b0;
    reg current_access = 1'b0;

    wire current_valid;
    wire [511:0] current_data;
    wire [31:0] current_page_index;
    wire [31:0] current_next_page;
    wire [3:0] current_entry_count;
    wire list_read_req;
    wire [63:0] list_read_addr;
    wire [7:0] list_read_len;
    reg list_read_grant = 1'b0;
    reg [127:0] list_read_rdata = 128'd0;
    reg [1:0] list_read_rresp = 2'b00;
    reg list_read_rvalid = 1'b0;
    wire list_read_rready;
    wire current_hit_event;
    wire next_hit_event;
    wire request_event;
    wire completion_event;
    wire wait_event;
    wire error;
    wire [1:0] error_resp;

    integer request_count = 0;
    integer promote_cycles = 0;
    integer current_hit_count = 0;
    integer next_hit_count = 0;
    integer request_event_count = 0;
    integer completion_event_count = 0;
    integer wait_cycle_count = 0;
    integer clock_count = 0;
    integer advance_clock, publication_clock;
    integer offset, first_request_count;
    reg check_publication = 1'b0;

    always #4 clk = ~clk;

    always @(posedge clk) begin
        clock_count = clock_count + 1;
        if (check_publication && advance_page)
            advance_clock = clock_count;
        if (check_publication && dut.fetch_last && dut.fetch_active &&
            dut.fetch_into_prefetch)
            publication_clock = clock_count;
        if (current_hit_event)
            current_hit_count = current_hit_count + 1;
        if (next_hit_event)
            next_hit_count = next_hit_count + 1;
        if (request_event)
            request_event_count = request_event_count + 1;
        if (completion_event)
            completion_event_count = completion_event_count + 1;
        if (wait_event)
            wait_cycle_count = wait_cycle_count + 1;
    end

    mygpu_tile_page_prefetch dut (
        .clk(clk),
        .resetn(resetn),
        .start(start),
        .enable(enable),
        .list_base_addr(list_base_addr),
        .first_page_index(first_page_index),
        .advance_page(advance_page),
        .current_access(current_access),
        .current_valid(current_valid),
        .current_data(current_data),
        .current_page_index(current_page_index),
        .current_next_page(current_next_page),
        .current_entry_count(current_entry_count),
        .list_read_req(list_read_req),
        .list_read_addr(list_read_addr),
        .list_read_len(list_read_len),
        .list_read_grant(list_read_grant),
        .list_read_rdata(list_read_rdata),
        .list_read_rresp(list_read_rresp),
        .list_read_rvalid(list_read_rvalid),
        .list_read_rready(list_read_rready),
        .current_hit_event(current_hit_event),
        .next_hit_event(next_hit_event),
        .request_event(request_event),
        .completion_event(completion_event),
        .wait_event(wait_event),
        .error(error),
        .error_resp(error_resp)
    );

    function [31:0] page_entry;
        input [511:0] page;
        input integer slot;
        begin
            page_entry = page[slot * 32 +: 32];
        end
    endfunction

    task start_list;
        input [31:0] first_page;
        begin
            @(negedge clk);
            first_page_index = first_page;
            start = 1'b1;
            @(negedge clk);
            start = 1'b0;
        end
    endtask

    task grant_request;
        input [31:0] expected_page;
        reg [63:0] expected_addr;
        integer wait_cycles;
        begin
            expected_addr = list_base_addr + (expected_page << 6);
            wait_cycles = 0;
            while (!list_read_req && wait_cycles < 40) begin
                @(posedge clk);
                wait_cycles = wait_cycles + 1;
            end
            if (!list_read_req) begin
                $display("FAIL page %0d request did not appear",
                         expected_page);
                $finish;
            end
            if (list_read_addr != expected_addr || list_read_len != 8'd3) begin
                $display("FAIL page %0d request addr=%h len=%0d",
                         expected_page, list_read_addr, list_read_len);
                $finish;
            end

            repeat (3) begin
                @(posedge clk);
                if (!list_read_req || list_read_addr != expected_addr) begin
                    $display("FAIL request changed under AR backpressure");
                    $finish;
                end
            end

            @(negedge clk);
            list_read_grant = 1'b1;
            @(posedge clk);
            #1;
            request_count = request_count + 1;
            @(negedge clk);
            list_read_grant = 1'b0;
        end
    endtask

    task send_beat;
        input [127:0] data;
        begin
            while (!list_read_rready) @(posedge clk);
            @(negedge clk);
            list_read_rdata = data;
            list_read_rresp = 2'b00;
            list_read_rvalid = 1'b1;
            @(posedge clk);
            @(negedge clk);
            list_read_rvalid = 1'b0;
            list_read_rdata = 128'd0;
        end
    endtask

    task send_page;
        input [31:0] first_entry;
        input [3:0] entry_count;
        input [31:0] next_page;
        reg [127:0] beat;
        integer i;
        begin
            for (i = 0; i < 3; i = i + 1) begin
                beat = {
                    first_entry + i * 4 + 3,
                    first_entry + i * 4 + 2,
                    first_entry + i * 4 + 1,
                    first_entry + i * 4
                };
                send_beat(beat);
            end
            beat = {
                28'd0,
                entry_count,
                next_page,
                first_entry + 13,
                first_entry + 12
            };
            send_beat(beat);
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        resetn = 1'b1;

        start_list(32'd5);
        grant_request(32'd5);
        send_page(32'd100, 4'd14, 32'd9);

        while (!current_valid) @(posedge clk);
        #1;
        if (current_page_index != 32'd5 ||
            current_next_page != 32'd9 ||
            current_entry_count != 4'd14 ||
            page_entry(current_data, 0) != 32'd100 ||
            page_entry(current_data, 13) != 32'd113) begin
            $display("FAIL first current page metadata/data");
            $finish;
        end

        @(negedge clk);
        current_access = 1'b1;
        @(posedge clk);
        @(negedge clk);
        current_access = 1'b0;

        grant_request(32'd9);
        if (!current_valid || current_page_index != 32'd5) begin
            $display("FAIL current page was lost during look-ahead request");
            $finish;
        end
        send_page(32'd200, 4'd3, 32'hffff_ffff);
        repeat (3) @(posedge clk);

        @(negedge clk);
        advance_page = 1'b1;
        @(posedge clk);
        @(negedge clk);
        advance_page = 1'b0;

        promote_cycles = 0;
        while ((!current_valid || current_page_index != 32'd9) &&
               promote_cycles < 8) begin
            @(posedge clk);
            promote_cycles = promote_cycles + 1;
        end
        #1;
        if (!current_valid || current_page_index != 32'd9 ||
            current_next_page != 32'hffff_ffff ||
            current_entry_count != 4'd3 ||
            page_entry(current_data, 0) != 32'd200 ||
            page_entry(current_data, 2) != 32'd202) begin
            $display("FAIL prefetched page was not promoted");
            $finish;
        end
        if (promote_cycles > 6) begin
            $display("FAIL prefetched page promotion took %0d cycles",
                     promote_cycles);
            $finish;
        end

        @(negedge clk);
        current_access = 1'b1;
        @(posedge clk);
        @(negedge clk);
        current_access = 1'b0;

        @(negedge clk);
        advance_page = 1'b1;
        @(posedge clk);
        @(negedge clk);
        advance_page = 1'b0;
        repeat (3) @(posedge clk);
        if (current_valid || current_page_index != 32'hffff_ffff) begin
            $display("FAIL terminal page did not advance to PAGE_NULL");
            $finish;
        end
        if (request_count != 2 || error || error_resp != 2'b00) begin
            $display("FAIL requests=%0d error=%0d resp=%0d",
                     request_count, error, error_resp);
            $finish;
        end
        if (current_hit_count != 2 || next_hit_count != 1 ||
            request_event_count != 2 || completion_event_count != 2 ||
            wait_cycle_count == 0) begin
            $display(
                "FAIL telemetry current=%0d next=%0d req=%0d done=%0d wait=%0d",
                current_hit_count, next_hit_count, request_event_count,
                completion_event_count, wait_cycle_count);
            $finish;
        end

        $display(
            "tile-list stats current=%0d next=%0d req=%0d done=%0d wait=%0d",
            current_hit_count, next_hit_count, request_event_count,
            completion_event_count, wait_cycle_count);

        // Advance just before, on, and just after publication of a prefetched
        // page. Publication consumes the registered final AXI response beat.
        for (offset = -1; offset <= 1; offset = offset + 1) begin
            @(negedge clk);
            resetn = 0;
            repeat (3) @(negedge clk);
            resetn = 1;
            start = 1;
            first_request_count = request_event_count;
            @(negedge clk); start = 0;
            grant_request(5);
            send_page(100, 14, 9);
            grant_request(9);
            advance_clock = -100;
            publication_clock = -200;
            check_publication = 1;
            fork
                send_page(200, 3, 32'hffff_ffff);
                begin
                    repeat (4) @(posedge list_read_rvalid);
                    repeat (offset + 1) @(negedge clk);
                    advance_page = 1;
                    @(negedge clk); advance_page = 0;
                end
            join
            repeat (16) @(negedge clk);
            check_publication = 0;
            if (advance_clock - publication_clock != offset ||
                !current_valid || current_page_index != 9 ||
                current_next_page != 32'hffff_ffff || current_entry_count != 3 ||
                page_entry(current_data, 0) != 200 || page_entry(current_data, 2) != 202 ||
                request_event_count != first_request_count + 2 || list_read_req || error) begin
                $display("FAIL successor publication offset=%0d observed=%0d requests=%0d outstanding=%b",
                    offset, advance_clock - publication_clock,
                    request_event_count - first_request_count, list_read_req);
                $finish;
            end
            advance_page = 1;
            @(negedge clk); advance_page = 0;
            repeat (12) @(negedge clk);
            if (current_valid || current_page_index != 32'hffff_ffff ||
                list_read_req || wait_event || error) begin
                $display("FAIL unexpected read or wait on terminal page, offset=%0d",offset);
                $finish;
            end
            $display("PASS successor publication advance offset=%0d, two page reads and NULL termination",offset);
        end

        // A page reporting zero entries latches an error until reset or start.
        start_list(32'd17);
        grant_request(32'd17);
        send_page(32'd300, 4'd0, 32'hffff_ffff);
        wait (error);
        start_list(32'd23);
        if (error !== 1'b0 || current_valid !== 1'b0 || current_page_index !== 32'd23)
            $fatal(1, "new list did not clear the fault and select page 23");
        grant_request(32'd23);
        send_page(32'd400, 4'd2, 32'hffff_ffff);
        wait (current_valid);
        @(negedge clk);
        if (current_entry_count !== 4'd2 || page_entry(current_data, 0) !== 32'd400 ||
            page_entry(current_data, 1) !== 32'd401)
            $fatal(1, "wrong page contents after restarting a faulted list");
        $display("PASS new list reads its own page after a fault without reset");

        // Present another valid first-page index while resetting an active list.
        first_page_index = 32'd31;
        start = 1'b1;
        resetn = 1'b0;
        @(negedge clk);
        start = 1'b0;
        resetn = 1'b1;
        repeat (12) begin
            if (current_valid !== 1'b0 || current_page_index !== 32'hffff_ffff ||
                current_entry_count !== 4'd0 || list_read_req !== 1'b0 || wait_event !== 1'b0)
                $fatal(1, "reset with start asserted left a page or read pending");
            @(negedge clk);
        end
        $display("PASS reset takes priority over a simultaneous list start");
        $display("PASS tile-list prefetch staged promotion");
        $finish;
    end

    initial begin
        repeat (1000) @(posedge clk);
        $display("FAIL tile-list prefetch test timed out");
        $finish;
    end
endmodule
