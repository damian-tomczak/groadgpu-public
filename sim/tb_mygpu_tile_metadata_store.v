`timescale 1ns / 1ps

module tb_mygpu_tile_metadata_store;
    reg clk = 1'b0;
    reg [11:0] read_addr = 12'd0;
    wire [31:0] count_rdata;
    wire [31:0] offset_rdata;
    wire [31:0] tail_rdata;
    wire [31:0] cursor_rdata;
    reg [11:0] write_addr = 12'd0;
    reg count_we = 1'b0;
    reg [31:0] count_wdata = 32'd0;
    reg offset_we = 1'b0;
    reg [31:0] offset_wdata = 32'd0;
    reg tail_we = 1'b0;
    reg [31:0] tail_wdata = 32'd0;
    reg cursor_we = 1'b0;
    reg [31:0] cursor_wdata = 32'd0;
    reg [31:0] current_head = 32'hffff_ffff;
    reg [31:0] current_tail = 32'hffff_ffff;
    reg [31:0] allocated_page = 32'd0;
    wire [31:0] committed_head;
    wire [31:0] committed_tail;
    wire patch_valid;
    wire [31:0] patch_page;
    wire [31:0] patch_next;
    reg [447:0] page_entries = 448'd0;
    reg [3:0] page_entry_count = 4'd0;
    reg [31:0] page_next = 32'hffff_ffff;
    wire [511:0] packed_page;
    reg [31:0] page_links [0:2];
    integer i;
    integer page_index;
    reg [127:0] shadow [0:4095];
    reg [127:0] expected_pipe [0:2];
    reg [31:0] rng = 32'h13579bdf;
    integer tick;
    integer p;

    always #4 clk = ~clk;

    mygpu_tile_metadata_store #(.ADDR_WIDTH(12)) dut (
        .clk(clk),
        .read_addr(read_addr),
        .count_rdata(count_rdata),
        .offset_rdata(offset_rdata),
        .tail_rdata(tail_rdata),
        .cursor_rdata(cursor_rdata),
        .write_addr(write_addr),
        .count_we(count_we),
        .count_wdata(count_wdata),
        .offset_we(offset_we),
        .offset_wdata(offset_wdata),
        .tail_we(tail_we),
        .tail_wdata(tail_wdata),
        .cursor_we(cursor_we),
        .cursor_wdata(cursor_wdata)
    );

    mygpu_tile_fifo_link_update link_update (
        .current_head(current_head),
        .current_tail(current_tail),
        .allocated_page(allocated_page),
        .committed_head(committed_head),
        .committed_tail(committed_tail),
        .patch_valid(patch_valid),
        .patch_page(patch_page),
        .patch_next(patch_next)
    );

    mygpu_tile_page_pack page_pack (
        .entries(page_entries),
        .entry_count(page_entry_count),
        .next_page(page_next),
        .page(packed_page)
    );

    task write_all;
        input [11:0] addr;
        input [31:0] count;
        input [31:0] offset;
        input [31:0] tail;
        input [31:0] cursor;
        begin
            @(negedge clk);
            write_addr = addr;
            count_wdata = count;
            offset_wdata = offset;
            tail_wdata = tail;
            cursor_wdata = cursor;
            count_we = 1'b1;
            offset_we = 1'b1;
            tail_we = 1'b1;
            cursor_we = 1'b1;
            @(posedge clk);
            @(negedge clk);
            count_we = 1'b0;
            offset_we = 1'b0;
            tail_we = 1'b0;
            cursor_we = 1'b0;
        end
    endtask

    task check_all;
        input [11:0] addr;
        input [31:0] count;
        input [31:0] offset;
        input [31:0] tail;
        input [31:0] cursor;
        begin
            read_addr = addr;
            @(posedge clk);
            @(posedge clk);
            @(posedge clk);
            @(negedge clk);
            if (count_rdata != count || offset_rdata != offset ||
                tail_rdata != tail ||
                cursor_rdata != cursor) begin
                $display("FAIL metadata addr=%0d got=%08x/%08x/%08x/%08x expected=%08x/%08x/%08x/%08x",
                         addr, count_rdata, offset_rdata, tail_rdata,
                         cursor_rdata, count, offset, tail, cursor);
                $finish;
            end
        end
    endtask

    initial begin
        write_all(11'd5, 32'd7, 32'hffff_ffff, 32'hffff_ffff,
                  32'd14);
        write_all(11'd2047, 32'd99, 32'h0001_2345, 32'h0001_2349,
                  32'd3);
        check_all(11'd5, 32'd7, 32'hffff_ffff, 32'hffff_ffff,
                  32'd14);
        check_all(11'd2047, 32'd99, 32'h0001_2345, 32'h0001_2349,
                  32'd3);

        @(negedge clk);
        write_addr = 11'd5;
        count_wdata = 32'd8;
        count_we = 1'b1;
        @(posedge clk);
        @(negedge clk);
        count_we = 1'b0;
        check_all(11'd5, 32'd8, 32'hffff_ffff, 32'hffff_ffff,
                  32'd14);

        // Fill every address, then change read/write addresses every cycle.
        // The independent model samples before writes (same-clock read-first).
        for (i = 0; i < 4096; i = i + 1) begin
            shadow[i] = {32'ha5000000+i, 32'h5a000000+i,
                         32'h12340000+i, 32'hfedc0000+i};
            write_all(i, shadow[i][127:96], shadow[i][95:64],
                      shadow[i][63:32], shadow[i][31:0]);
        end
        for (tick = 0; tick < 1027; tick = tick + 1) begin
            rng = rng ^ (rng << 13);
            rng = rng ^ (rng >> 17);
            rng = rng ^ (rng << 5);
            read_addr = rng[11:0];
            write_addr = (tick % 4 == 0) ? read_addr : rng[23:12];
            {count_we, offset_we, tail_we, cursor_we} = rng[27:24];
            count_wdata = rng;
            offset_wdata = ~rng;
            tail_wdata = rng ^ 32'h55aa55aa;
            cursor_wdata = tick;
            for (p = 2; p > 0; p = p - 1)
                expected_pipe[p] = expected_pipe[p-1];
            expected_pipe[0] = shadow[read_addr];
            if (count_we) shadow[write_addr][127:96] = count_wdata;
            if (offset_we) shadow[write_addr][95:64] = offset_wdata;
            if (tail_we) shadow[write_addr][63:32] = tail_wdata;
            if (cursor_we) shadow[write_addr][31:0] = cursor_wdata;
            @(posedge clk);
            @(negedge clk);
            if (tick >= 2 && {count_rdata, offset_rdata, tail_rdata, cursor_rdata}
                    !== expected_pipe[2])
                $fatal(1, "FAIL metadata three-cycle stream tick=%0d", tick);
        end
        {count_we, offset_we, tail_we, cursor_we} = 4'd0;
        $display("PASS metadata three-cycle stream: 1025 tuples, masked writes and read-first collisions");

        for (i = 0; i < 14; i = i + 1)
            page_entries[i*32 +: 32] = i;
        page_entry_count = 4'd14;
        page_next = 32'h1234_5678;
        #1;
        if (packed_page[447:0] != page_entries ||
            packed_page[479:448] != page_next ||
            packed_page[483:480] != page_entry_count ||
            packed_page[511:484] != 28'd0) begin
            $display("FAIL tile page layout");
            $finish;
        end

        page_links[0] = 32'hffff_ffff;
        page_links[1] = 32'hffff_ffff;
        page_links[2] = 32'hffff_ffff;
        for (i = 0; i < 3; i = i + 1) begin
            allocated_page = i;
            #1;
            if (patch_valid)
                page_links[patch_page] = patch_next;
            current_head = committed_head;
            current_tail = committed_tail;
            #1;
        end
        page_index = current_head;
        for (i = 0; i < 3; i = i + 1) begin
            if (page_index != i) begin
                $display("FAIL FIFO page order step=%0d page=%0d",
                         i, page_index);
                $finish;
            end
            page_index = page_links[page_index];
        end
        if (page_index != 32'hffff_ffff || current_tail != 32'd2) begin
            $display("FAIL FIFO page termination head=%08x tail=%08x next=%08x",
                     current_head, current_tail, page_index);
            $finish;
        end

        $display("PASS tile metadata fields and FIFO page order");
        $finish;
    end
endmodule
