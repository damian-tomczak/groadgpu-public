`timescale 1ns / 1ps

// Each tile has a pending page of up to 14 triangle IDs. Metadata tracks the
// total entry count, the cursor in that page and the head and tail of the DDR
// page list. An append queues the new entry and its metadata on the same edge.
module mygpu_tile_bin_storage #(
    parameter integer TILE_COUNT = 2048,
    parameter integer TILE_INDEX_WIDTH = $clog2(TILE_COUNT),
    parameter integer PAGE_WIDTH = 512,
    parameter [31:0] NULL_PAGE = 32'hffff_ffff
) (
    input wire clk,
    input wire resetn,

    input wire [TILE_INDEX_WIDTH-1:0] metadata_read_addr,
    input wire [TILE_INDEX_WIDTH-1:0] pending_read_addr,
    output wire [31:0] count_rdata,
    output wire [31:0] offset_rdata,
    output wire [31:0] tail_rdata,
    output wire [31:0] cursor_rdata,
    output wire [PAGE_WIDTH-1:0] pending_rdata,

    input wire [TILE_INDEX_WIDTH-1:0] bin_tile_index,
    input wire [TILE_INDEX_WIDTH-1:0] scan_tile_index,
    input wire clear_tile,
    input wire append_entry,
    input wire commit_bin_page,
    input wire commit_partial_page,
    input wire [31:0] entry_count,
    input wire [31:0] entry_cursor,
    input wire [31:0] page_head,
    input wire [31:0] page_tail,

    input wire capture_pending_word,
    input wire start_new_page,
    input wire [31:0] triangle_index,
    output reg [PAGE_WIDTH-1:0] pending_word
);

    function [PAGE_WIDTH-1:0] insert_list_entry;
        input [PAGE_WIDTH-1:0] word;
        input [3:0] slot;
        input [31:0] entry;
        begin
            insert_list_entry = word;
            case (slot)
                4'd0: insert_list_entry[31:0] = entry;
                4'd1: insert_list_entry[63:32] = entry;
                4'd2: insert_list_entry[95:64] = entry;
                4'd3: insert_list_entry[127:96] = entry;
                4'd4: insert_list_entry[159:128] = entry;
                4'd5: insert_list_entry[191:160] = entry;
                4'd6: insert_list_entry[223:192] = entry;
                4'd7: insert_list_entry[255:224] = entry;
                4'd8: insert_list_entry[287:256] = entry;
                4'd9: insert_list_entry[319:288] = entry;
                4'd10: insert_list_entry[351:320] = entry;
                4'd11: insert_list_entry[383:352] = entry;
                4'd12: insert_list_entry[415:384] = entry;
                default: insert_list_entry[447:416] = entry;
            endcase
        end
    endfunction

    always @(posedge clk) begin
        if (commit_bin_page)
            pending_word <= {PAGE_WIDTH{1'b0}};
        else if (capture_pending_word)
            pending_word <= pending_rdata;
    end

    wire [PAGE_WIDTH-1:0] pending_ram_wdata =
        start_new_page ?
            insert_list_entry({PAGE_WIDTH{1'b0}}, 4'd0,
                              triangle_index) :
            insert_list_entry(pending_word, entry_cursor[3:0],
                              triangle_index);
    reg pending_ram_we_q;
    reg [TILE_INDEX_WIDTH-1:0] pending_ram_waddr_q;
    reg [PAGE_WIDTH-1:0] pending_ram_wdata_q;

    // The address and page contents retire together one cycle after append.
    always @(posedge clk) begin
        if (!resetn)
            pending_ram_we_q <= 1'b0;
        else
            pending_ram_we_q <= append_entry;
        if (append_entry) begin
            pending_ram_waddr_q <= bin_tile_index;
            pending_ram_wdata_q <= pending_ram_wdata;
        end
    end

    mygpu_sync_ram #(
        .ADDR_WIDTH(TILE_INDEX_WIDTH),
        .DATA_WIDTH(PAGE_WIDTH),
        .DEPTH(TILE_COUNT)
    ) pending_tile_list_ram (
        .clk(clk),
        .we(pending_ram_we_q),
        .waddr(pending_ram_waddr_q),
        .wdata(pending_ram_wdata_q),
        .raddr(pending_read_addr),
        .rdata(pending_rdata)
    );

    // The address register and the three read stages in tile_metadata_store
    // deliver all four fields together after four clocks.
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg [TILE_INDEX_WIDTH-1:0] tile_metadata_read_addr_q;
    always @(posedge clk)
        tile_metadata_read_addr_q <= metadata_read_addr;

    wire tile_metadata_iter_write =
        commit_bin_page || append_entry;
    wire [TILE_INDEX_WIDTH-1:0] tile_metadata_write_addr =
        tile_metadata_iter_write ? bin_tile_index : scan_tile_index;
    wire tile_metadata_count_we =
        clear_tile || append_entry;
    wire tile_metadata_offset_we =
        clear_tile || commit_bin_page || commit_partial_page;
    wire tile_metadata_cursor_we =
        clear_tile || append_entry || commit_partial_page;
    wire tile_metadata_tail_we =
        clear_tile || commit_bin_page || commit_partial_page;
    wire [31:0] tile_metadata_count_wdata =
        append_entry ?
            entry_count + 32'd1 : 32'd0;
    wire [31:0] tile_metadata_offset_wdata =
        commit_bin_page || commit_partial_page ?
            page_head : NULL_PAGE;
    wire [31:0] tile_metadata_tail_wdata =
        commit_bin_page || commit_partial_page ?
            page_tail : NULL_PAGE;
    wire [31:0] tile_metadata_cursor_wdata =
        append_entry ?
            entry_cursor + 32'd1 : 32'd0;

    // Stage the address, field enables and data together. Consecutive masked
    // writes and the frame-start clear sweep retire in command order.
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg [TILE_INDEX_WIDTH-1:0] tile_metadata_write_addr_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg tile_metadata_count_we_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg tile_metadata_offset_we_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg tile_metadata_tail_we_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg tile_metadata_cursor_we_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg [31:0] tile_metadata_count_wdata_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg [31:0] tile_metadata_offset_wdata_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg [31:0] tile_metadata_tail_wdata_q;
    (* DONT_TOUCH = "TRUE", shreg_extract = "no" *)
    reg [31:0] tile_metadata_cursor_wdata_q;

    always @(posedge clk) begin
        // An already queued tuple may retire on the first reset edge. Every
        // new frame clears all active metadata before issuing dependent reads.
        if (!resetn) begin
            tile_metadata_count_we_q <= 1'b0;
            tile_metadata_offset_we_q <= 1'b0;
            tile_metadata_tail_we_q <= 1'b0;
            tile_metadata_cursor_we_q <= 1'b0;
        end else begin
            tile_metadata_count_we_q <= tile_metadata_count_we;
            tile_metadata_offset_we_q <= tile_metadata_offset_we;
            tile_metadata_tail_we_q <= tile_metadata_tail_we;
            tile_metadata_cursor_we_q <= tile_metadata_cursor_we;
        end
        // Free-running payload avoids a shared write-enable fanout to its FFs.
        tile_metadata_write_addr_q <= tile_metadata_write_addr;
        tile_metadata_count_wdata_q <= tile_metadata_count_wdata;
        tile_metadata_offset_wdata_q <= tile_metadata_offset_wdata;
        tile_metadata_tail_wdata_q <= tile_metadata_tail_wdata;
        tile_metadata_cursor_wdata_q <= tile_metadata_cursor_wdata;
    end

    mygpu_tile_metadata_store #(
        .ADDR_WIDTH(TILE_INDEX_WIDTH),
        .STORAGE_ADDR_WIDTH(TILE_INDEX_WIDTH > 12 ? TILE_INDEX_WIDTH : 12)
    ) tile_metadata_store (
        .clk(clk),
        .read_addr(tile_metadata_read_addr_q),
        .count_rdata(count_rdata),
        .offset_rdata(offset_rdata),
        .tail_rdata(tail_rdata),
        .cursor_rdata(cursor_rdata),
        .write_addr(tile_metadata_write_addr_q),
        .count_we(tile_metadata_count_we_q),
        .count_wdata(tile_metadata_count_wdata_q),
        .offset_we(tile_metadata_offset_we_q),
        .offset_wdata(tile_metadata_offset_wdata_q),
        .tail_we(tile_metadata_tail_we_q),
        .tail_wdata(tile_metadata_tail_wdata_q),
        .cursor_we(tile_metadata_cursor_we_q),
        .cursor_wdata(tile_metadata_cursor_wdata_q)
    );

endmodule
