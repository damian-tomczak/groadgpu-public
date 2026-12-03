`timescale 1ns/1ps

// Exercise the GPU-domain end of the BAR protocol with the real arithmetic
// engine. Consecutive dword writes model a full write FIFO draining at 1/clk.
module tb_mygpu_vertex_lighting_mmio;
    reg clk=0, resetn=0, write_valid=0;
    reg [11:0] write_offset=0;
    reg [127:0] write_data=0;
    reg [15:0] write_strobe=0;
    wire [127:0] readback;
    always #1.25 clk=~clk;

    mygpu_vertex_lighting_mmio dut (.*);

    task automatic wr(input [11:0] offset, input [15:0] strobe, input [127:0] data);
        @(negedge clk);
        write_valid=1;
        write_offset=offset;
        write_strobe=strobe;
        write_data=data;
    endtask

    task automatic idle;
        @(negedge clk);
        write_valid=0;
    endtask

    // Exercise both narrow and aligned-down write addresses. In both cases
    // the physical byte lanes of a completed write identify the dword.
    task automatic operand(input integer idx, input [31:0] value);
        wr(12'h800 + ((idx % 8 < 4 ? idx : (idx & ~3)) * 4),
           16'h000f << (4 * (idx % 4)),
           {96'd0,value} << (32 * (idx % 4)));
    endtask

    task automatic packet(input [31:0] token, input bit green);
        integer i;
        reg [31:0] value;
        wr(12'h180,16'h000f,token);
        for (i=0; i<24; i=i+1) begin
            value=0;
            if (green) begin
                case (i)
                    0: value=1<<7;
                    6,11,13: value=65536;
                endcase
            end else begin
                case (i)
                    13: value=49152; // alpha
                    20: value=32768;
                    21: value=16384;
                    22: value=65536;
                endcase
            end
            operand(i,value);
        end
        if (green) begin
            // Only light 7 is enabled. Its 21 words start at 32 + 7*24.
            for (i=0; i<21; i=i+1) begin
                value=0;
                case (i)
                    2,8,18: value=65536;
                    16: value=-65536;
                endcase
                operand(200+i,value);
            end
        end
        wr(12'h190,16'h000f,green ? 45 : 24);
    endtask

    task automatic finished(input [30:0] token, input bit bad, input [31:0] rgba);
        integer i;
        idle();
        for (i=0;i<100000 && readback[63:32] !== {1'b0,token};i=i+1)
            @(negedge clk);
        if (readback !== {bad,token,rgba,1'b0,token,32'h4c495431})
            $fatal(1,"bad transaction %0d status %h, expected error %b color %h",token,readback,bad,rgba);
    endtask

    initial begin
        repeat (4) @(negedge clk);
        resetn=1;
        if (readback !== 128'h00000000_00000000_00000000_4c495431)
            $fatal(1,"invalid reset status %h",readback);
        packet(1,0);
        finished(1,0,32'hbf8040ff);
        packet(2,1);
        finished(2,0,32'hff00ff00);

        // A write outside the 224 operands must not enter the engine.
        wr(12'h180,16'h000f,3);
        operand(224,32'hdeadbeef);
        wr(12'h190,16'h000f,1);
        finished(3,1,0);
        wr(12'h180,16'h000f,4);
        operand(0,0);
        wr(12'h800,16'h0003,32'habab);
        wr(12'h190,16'h000f,1);
        finished(4,1,0);

        // Abort a real calculation, then submit a new context and leave it
        // running to completion. Late DONE from an older request is invalid.
        packet(5,1);
        idle();
        repeat (50) @(negedge clk);
        wr(12'h180,16'h000f,0);
        idle();
        repeat (4000) @(negedge clk);
        if (readback !== 128'h4c495431)
            $fatal(1,"canceled token published %h",readback);
        packet(6,0);
        finished(6,0,32'hbf8040ff);
        packet(7,1);
        idle();
        repeat (30) @(negedge clk);
        resetn=0;
        repeat (4) @(negedge clk);
        resetn=1;
        packet(1,1);
        finished(1,0,32'hff00ff00);
        $display("PASS lighting MMIO: sparse lights, lane masks, cancel, counts, reset and token reuse");
        $finish;
    end
endmodule
