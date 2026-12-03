`timescale 1ns / 1ps

// FuryGPU stores a complete POT mip chain from the smallest level to the
// largest. The ROM returns the selected level's offset in 4x4-tile units.
// Its published implementation uses two 4096x9 ROMs for the 18-bit result and
// a two-cycle address/read pipeline.
module mygpu_fury_mip_offset_rom #(
    parameter integer SLOT_WIDTH = 2
) (
    input wire clk,
    input wire resetn,
    input wire in_valid,
    input wire [SLOT_WIDTH-1:0] in_slot,
    input wire [3:0] in_width_log2,
    input wire [3:0] in_height_log2,
    input wire [3:0] in_level,
    output reg out_valid,
    output reg [SLOT_WIDTH-1:0] out_slot,
    output reg [17:0] out_tile_offset
);

    (* ram_style = "block" *) reg [8:0] offset_rom_low [0:4095];
    (* ram_style = "block" *) reg [8:0] offset_rom_high [0:4095];

    reg address_valid;
    reg [11:0] address_q;
    reg [SLOT_WIDTH-1:0] address_slot_q;
    reg read_valid;
    reg [SLOT_WIDTH-1:0] read_slot_q;
    reg [8:0] read_low_q;
    reg [8:0] read_high_q;

    initial begin
        $readmemh("mygpu_fury_mip_offset_low.mem", offset_rom_low);
        $readmemh("mygpu_fury_mip_offset_high.mem", offset_rom_high);
    end

    always @(posedge clk) begin
        if (!resetn) begin
            address_valid <= 1'b0;
            read_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            address_valid <= in_valid;
            if (in_valid) begin
                address_q <= {in_width_log2, in_height_log2, in_level};
                address_slot_q <= in_slot;
            end

            read_valid <= address_valid;
            if (address_valid) begin
                read_low_q <= offset_rom_low[address_q];
                read_high_q <= offset_rom_high[address_q];
                read_slot_q <= address_slot_q;
            end

            out_valid <= read_valid;
            if (read_valid) begin
                out_slot <= read_slot_q;
                out_tile_offset <= {read_high_q, read_low_q};
            end
        end
    end

endmodule
