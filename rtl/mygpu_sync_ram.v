`timescale 1ns / 1ps

module mygpu_sync_ram #(
    parameter integer ADDR_WIDTH = 11,
    parameter integer DATA_WIDTH = 128,
    parameter integer DEPTH = 2048
) (
    input wire clk,
    input wire we,
    input wire [ADDR_WIDTH-1:0] waddr,
    input wire [DATA_WIDTH-1:0] wdata,
    input wire [ADDR_WIDTH-1:0] raddr,
    output reg [DATA_WIDTH-1:0] rdata
);
    (* ram_style = "block", cascade_height = 1 *)
    reg [DATA_WIDTH-1:0] ram [0:DEPTH-1];

    always @(posedge clk) begin
        if (we) begin
            ram[waddr] <= wdata;
        end
        rdata <= ram[raddr];
    end
endmodule
