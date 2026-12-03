`timescale 1ns / 1ps

module mygpu_palette_ram (
    input wire clk,
    input wire write_enable,
    input wire [7:0] write_addr,
    input wire [31:0] write_data,
    input wire [7:0] read_addr,
    output reg [31:0] read_data
);
    (* ram_style = "block", cascade_height = 1 *)
    reg [31:0] memory [0:255];

    always @(posedge clk) begin
        if (write_enable)
            memory[write_addr] <= write_data;
        read_data <= memory[read_addr];
    end
endmodule
