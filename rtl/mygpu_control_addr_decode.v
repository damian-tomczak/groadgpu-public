`timescale 1ns / 1ps

module mygpu_control_addr_decode #(
    parameter integer ADDR_WIDTH = 64,
    parameter [ADDR_WIDTH-1:0] CONTROL_OFFSET = 64'h00ff_0000,
    parameter [ADDR_WIDTH-1:0] CONTROL_ALIAS = 64'h0001_0000
) (
    input wire [ADDR_WIDTH-1:0] addr,
    output wire [ADDR_WIDTH-1:0] local_addr,
    output wire control_hit
);

    assign local_addr = {{(ADDR_WIDTH-24){1'b0}}, addr[23:0]};
    assign control_hit =
        (local_addr[23:12] == CONTROL_OFFSET[23:12]) ||
        (local_addr[23:12] == CONTROL_ALIAS[23:12]);

endmodule
