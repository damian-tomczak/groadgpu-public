`timescale 1ns / 1ps

module mygpu_texture_descriptor_cache #(
    parameter integer ENTRY_COUNT = 16,
    parameter integer INDEX_WIDTH = 4,
    parameter integer TAG_WIDTH = 12,
    parameter integer DATA_WIDTH = 128
) (
    input wire clk,
    input wire resetn,
    input wire flush,

    input wire [TAG_WIDTH-1:0] lookup_index,
    output wire lookup_hit,
    output wire [DATA_WIDTH-1:0] lookup_data,
    output wire [TAG_WIDTH-1:0] lookup_tag,
    output wire lookup_valid,

    input wire write_valid,
    input wire [TAG_WIDTH-1:0] write_index,
    input wire [DATA_WIDTH-1:0] write_data
);
    reg entry_valid [0:ENTRY_COUNT-1];
    wire [TAG_WIDTH-1:0] entry_tag [0:ENTRY_COUNT-1];
    (* ram_style = "distributed" *)
    reg [DATA_WIDTH-1:0] entry_data [0:ENTRY_COUNT-1];
    reg write_valid_q;
    reg [TAG_WIDTH-1:0] write_index_q;
    reg [DATA_WIDTH-1:0] write_data_q;

    wire [INDEX_WIDTH-1:0] lookup_slot =
        lookup_index[INDEX_WIDTH-1:0];
    wire [INDEX_WIDTH-1:0] write_slot =
        write_index_q[INDEX_WIDTH-1:0];

    assign lookup_hit = entry_valid[lookup_slot] &&
        entry_tag[lookup_slot] == lookup_index;
    assign lookup_data = entry_data[lookup_slot];
    assign lookup_tag = entry_tag[lookup_slot];
    assign lookup_valid = entry_valid[lookup_slot];

    // The descriptor response is registered before it reaches the LUTRAM
    // write ports. Besides decoupling the cache from the renderer scheduler,
    // this avoids placing the full AXI/FSM validity cone on a RAM write-enable
    // pin with a substantially tighter setup requirement than a flip-flop.
    always @(posedge clk) begin
        if (!resetn || flush) begin
            write_valid_q <= 1'b0;
        end else begin
            write_valid_q <= write_valid;
        end
    end

    // Payload is hidden until write_valid_q commits the entry. Sampling it
    // independently removes reset and write_valid from the CE of this wide
    // register boundary while preserving the one-cycle write command.
    always @(posedge clk) begin
        write_index_q <= write_index;
        write_data_q <= write_data;
    end

    integer entry_i;
    always @(posedge clk) begin
        if (!resetn || flush) begin
            for (entry_i = 0; entry_i < ENTRY_COUNT;
                 entry_i = entry_i + 1)
                entry_valid[entry_i] <= 1'b0;
        end else if (write_valid_q) begin
            entry_valid[write_slot] <= 1'b1;
        end
    end

    // Keep full tags in explicit per-entry registers, not an inferred RAM.
    // Tag, payload and valid still commit from the same registered command.
    genvar tag_i;
    generate
        for (tag_i = 0; tag_i < ENTRY_COUNT; tag_i = tag_i + 1) begin : tag_entries
            localparam [INDEX_WIDTH-1:0] SLOT = tag_i;
            reg [TAG_WIDTH-1:0] tag_q;
            always @(posedge clk) begin
                if (write_valid_q && write_slot == SLOT)
                    tag_q <= write_index_q;
            end
            assign entry_tag[tag_i] = tag_q;
        end
    endgenerate

    // Data and tags need no reset mux: entry_valid hides invalid payloads.
    always @(posedge clk) begin
        if (write_valid_q) begin
            entry_data[write_slot] <= write_data_q;
        end
    end
endmodule
