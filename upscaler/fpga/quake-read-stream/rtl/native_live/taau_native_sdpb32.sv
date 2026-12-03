// One explicit Gowin 16-Kbit simple-dual-port block, 512x32. This wrapper
// follows GW5A SDPB: low ADA[3:0] are write-byte enables at width32;
// ADA[4] is unused, while ADB[4:0] are alignment bits. READ_MODE=0
// still has the synchronous memory-output latch (one read-clock edge).
// No reset clears memory. The mailbox publishes ownership only after writes.
module taau_native_sdpb32(
    input wire write_clk,write_enable,input wire [8:0] write_address,
    input wire [31:0] write_data,
    input wire read_clk,read_enable,input wire [8:0] read_address,
    output wire [31:0] read_data
);
    SDPB #(.READ_MODE(1'b0),.BIT_WIDTH_0(32),.BIT_WIDTH_1(32),
        .BLK_SEL_0(3'b000),.BLK_SEL_1(3'b000),.RESET_MODE("SYNC")) storage(
        .DO(read_data),.DI(write_data),
        .BLKSELA(3'b000),.BLKSELB(3'b000),
        .ADA({write_address,1'b0,4'b1111}),.ADB({read_address,5'b00000}),
        .CLKA(write_clk),.CLKB(read_clk),.CEA(write_enable),.CEB(read_enable),
        .OCE(1'b1),.RESET(1'b0)
    );
endmodule
