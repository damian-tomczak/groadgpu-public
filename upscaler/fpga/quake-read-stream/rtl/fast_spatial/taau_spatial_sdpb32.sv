// GW5A SDPB32, synchronous one-edge read. At width32 ADA[3:0] are
// byte write enables. Memory is not reset; row ownership publishes validity.
module taau_spatial_sdpb32(
    input wire clk, write_enable,
    input wire [8:0] write_address, read_address,
    input wire [31:0] write_data, input wire [3:0] write_keep,
    input wire read_enable, output wire [31:0] read_data
);
    SDPB #(.READ_MODE(1'b0),.BIT_WIDTH_0(32),.BIT_WIDTH_1(32),
        .BLK_SEL_0(3'b000),.BLK_SEL_1(3'b000),.RESET_MODE("SYNC")) memory(
        .DO(read_data),.DI(write_data),.BLKSELA(3'b000),.BLKSELB(3'b000),
        .ADA({write_address,1'b0,write_keep}),.ADB({read_address,5'b0}),
        .CLKA(clk),.CLKB(clk),.CEA(write_enable),.CEB(read_enable),
        .OCE(1'b1),.RESET(1'b0)
    );
endmodule
