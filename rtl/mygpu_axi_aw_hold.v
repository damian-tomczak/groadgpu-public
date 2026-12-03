`timescale 1ns / 1ps

module mygpu_axi_aw_hold #(
    parameter integer ADDR_WIDTH = 64
) (
    input wire clk,
    input wire resetn,

    input wire in_valid,
    input wire [ADDR_WIDTH-1:0] in_addr,
    output wire in_ready,

    output reg out_valid,
    output reg [ADDR_WIDTH-1:0] out_addr,
    input wire out_ready
);

    assign in_ready = !out_valid;

    always @(posedge clk) begin
        if (!resetn) begin
            out_valid <= 1'b0;
        end else if (out_valid) begin
            if (out_ready)
                out_valid <= 1'b0;
        end else if (in_valid) begin
            out_valid <= 1'b1;
            out_addr <= in_addr;
        end
    end

endmodule
