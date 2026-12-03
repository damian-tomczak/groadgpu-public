`timescale 1ns / 1ps

module mygpu_tile_metadata_store #(
    parameter integer ADDR_WIDTH = 11,
    parameter integer STORAGE_ADDR_WIDTH = 12
) (
    input wire clk,

    input wire [ADDR_WIDTH-1:0] read_addr,
    output wire [31:0] count_rdata,
    output wire [31:0] offset_rdata,
    output wire [31:0] tail_rdata,
    output wire [31:0] cursor_rdata,

    input wire [ADDR_WIDTH-1:0] write_addr,
    input wire count_we,
    input wire [31:0] count_wdata,
    input wire offset_we,
    input wire [31:0] offset_wdata,
    input wire tail_we,
    input wire [31:0] tail_wdata,
    input wire cursor_we,
    input wire [31:0] cursor_wdata
);

    localparam integer STORAGE_DEPTH = 1 << STORAGE_ADDR_WIDTH;
    localparam integer ADDR_PAD = STORAGE_ADDR_WIDTH - ADDR_WIDTH;

    // Metadata is consumed by the central scheduler. Mapping these four small
    // arrays to the single KU5P URAM column forced every control path to cross
    // much of the device. BRAM columns can be placed beside the scheduler and
    // leave URAM to the per-lane texture data caches.
    (* ram_style = "block" *) reg [31:0] count_mem [0:STORAGE_DEPTH-1];
    (* ram_style = "block" *) reg [31:0] offset_mem [0:STORAGE_DEPTH-1];
    (* ram_style = "block" *) reg [31:0] tail_mem [0:STORAGE_DEPTH-1];
    (* ram_style = "block" *) reg [31:0] cursor_mem [0:STORAGE_DEPTH-1];

    reg [31:0] count_rdata_raw;
    reg [31:0] offset_rdata_raw;
    reg [31:0] tail_rdata_raw;
    reg [31:0] cursor_rdata_raw;

    // The first two stages are eligible for BRAM latch/output-register
    // absorption. Keep only the third, fabric stage protected from merging
    // into the scheduler. Read latency is three clocks for all four fields.
    (* shreg_extract = "no" *) reg [31:0] count_rdata_bram;
    (* shreg_extract = "no" *) reg [31:0] offset_rdata_bram;
    (* shreg_extract = "no" *) reg [31:0] tail_rdata_bram;
    (* shreg_extract = "no" *) reg [31:0] cursor_rdata_bram;
    (* DONT_TOUCH = "TRUE" *) reg [31:0] count_rdata_q;
    (* DONT_TOUCH = "TRUE" *) reg [31:0] offset_rdata_q;
    (* DONT_TOUCH = "TRUE" *) reg [31:0] tail_rdata_q;
    (* DONT_TOUCH = "TRUE" *) reg [31:0] cursor_rdata_q;

    assign count_rdata = count_rdata_q;
    assign offset_rdata = offset_rdata_q;
    assign tail_rdata = tail_rdata_q;
    assign cursor_rdata = cursor_rdata_q;

    wire [STORAGE_ADDR_WIDTH-1:0] storage_read_addr =
        {{ADDR_PAD{1'b0}}, read_addr};
    wire [STORAGE_ADDR_WIDTH-1:0] storage_write_addr =
        {{ADDR_PAD{1'b0}}, write_addr};

    always @(posedge clk) begin
        count_rdata_raw <= count_mem[storage_read_addr];
        count_rdata_bram <= count_rdata_raw;
        count_rdata_q <= count_rdata_bram;
        if (count_we) begin
            count_mem[storage_write_addr] <= count_wdata;
        end
    end

    always @(posedge clk) begin
        offset_rdata_raw <= offset_mem[storage_read_addr];
        offset_rdata_bram <= offset_rdata_raw;
        offset_rdata_q <= offset_rdata_bram;
        if (offset_we) begin
            offset_mem[storage_write_addr] <= offset_wdata;
        end
    end

    always @(posedge clk) begin
        tail_rdata_raw <= tail_mem[storage_read_addr];
        tail_rdata_bram <= tail_rdata_raw;
        tail_rdata_q <= tail_rdata_bram;
        if (tail_we) begin
            tail_mem[storage_write_addr] <= tail_wdata;
        end
    end

    always @(posedge clk) begin
        cursor_rdata_raw <= cursor_mem[storage_read_addr];
        cursor_rdata_bram <= cursor_rdata_raw;
        cursor_rdata_q <= cursor_rdata_bram;
        if (cursor_we) begin
            cursor_mem[storage_write_addr] <= cursor_wdata;
        end
    end

endmodule

module mygpu_tile_fifo_link_update #(
    parameter [31:0] NULL_PAGE = 32'hffff_ffff
) (
    input wire [31:0] current_head,
    input wire [31:0] current_tail,
    input wire [31:0] allocated_page,
    output wire [31:0] committed_head,
    output wire [31:0] committed_tail,
    output wire patch_valid,
    output wire [31:0] patch_page,
    output wire [31:0] patch_next
);

    assign committed_head =
        current_head == NULL_PAGE ? allocated_page : current_head;
    assign committed_tail = allocated_page;
    assign patch_valid = current_tail != NULL_PAGE;
    assign patch_page = current_tail;
    assign patch_next = allocated_page;

endmodule

module mygpu_tile_page_pack #(
    parameter integer DATA_WIDTH = 128,
    parameter integer PAGE_BEATS = 4,
    parameter integer PAGE_ENTRIES = 14
) (
    input wire [PAGE_ENTRIES*32-1:0] entries,
    input wire [3:0] entry_count,
    input wire [31:0] next_page,
    output wire [DATA_WIDTH*PAGE_BEATS-1:0] page
);

    localparam integer PAGE_WIDTH = DATA_WIDTH * PAGE_BEATS;
    localparam integer ENTRY_BITS = PAGE_ENTRIES * 32;
    localparam integer PAD_WIDTH = PAGE_WIDTH - ENTRY_BITS - 36;

    assign page = {
        {PAD_WIDTH{1'b0}},
        entry_count,
        next_page,
        entries
    };

endmodule
