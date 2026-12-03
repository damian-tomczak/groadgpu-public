// Simulation model of the fixed SDPB configuration used by the read stream.
// Unwritten words intentionally remain X: correctness cannot depend on INIT.
module SDPB #(
    parameter READ_MODE=1'b0,
    parameter BIT_WIDTH_0=32,BIT_WIDTH_1=32,
    parameter [2:0] BLK_SEL_0=0,BLK_SEL_1=0,
    parameter RESET_MODE="SYNC"
)(
    output reg [31:0] DO,input wire [31:0] DI,
    input wire [2:0] BLKSELA,BLKSELB,input wire [13:0] ADA,ADB,
    input wire CLKA,CLKB,CEA,CEB,OCE,RESET
);
    reg [31:0] memory[0:511];
    initial if(READ_MODE!==1'b0||BIT_WIDTH_0!=32||BIT_WIDTH_1!=32||RESET_MODE!="SYNC")
        $fatal(1,"unsupported SDPB model geometry");
    always @(posedge CLKA)if(CEA&&BLKSELA==BLK_SEL_0)
        for(integer b=0;b<4;b=b+1)if(ADA[b])memory[ADA[13:5]][8*b+:8]<=DI[8*b+:8];
    always @(posedge CLKB)begin
        if(RESET)DO<=0;
        else if(CEB&&BLKSELB==BLK_SEL_1)DO<=memory[ADB[13:5]];
    end
endmodule

// The SDPB model uses its explicit RESET input. The testbench also declares
// GSR with GSRI held inactive, as required by the vendor models.
module GSR(input wire GSRI);
endmodule
