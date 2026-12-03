`timescale 1ns / 1ps

module tb_mygpu_fury_mip_offset_rom;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg in_valid = 1'b0;
    reg [1:0] in_slot = 2'd0;
    reg [3:0] in_width_log2 = 4'd0;
    reg [3:0] in_height_log2 = 4'd0;
    reg [3:0] in_level = 4'd0;
    wire out_valid;
    wire [1:0] out_slot;
    wire [17:0] out_tile_offset;

    always #5 clk = ~clk;

    mygpu_fury_mip_offset_rom dut (
        .clk(clk),
        .resetn(resetn),
        .in_valid(in_valid),
        .in_slot(in_slot),
        .in_width_log2(in_width_log2),
        .in_height_log2(in_height_log2),
        .in_level(in_level),
        .out_valid(out_valid),
        .out_slot(out_slot),
        .out_tile_offset(out_tile_offset)
    );

    task check_offset;
        input [1:0] slot;
        input [3:0] width_log2;
        input [3:0] height_log2;
        input [3:0] level;
        input [17:0] expected;
        begin
            @(negedge clk);
            in_slot = slot;
            in_width_log2 = width_log2;
            in_height_log2 = height_log2;
            in_level = level;
            in_valid = 1'b1;
            @(negedge clk);
            in_valid = 1'b0;
            @(negedge clk);
            @(negedge clk);
            if (!out_valid || out_slot != slot ||
                out_tile_offset != expected) begin
                $display("FAIL Fury mip ROM slot=%0d dims=%0d/%0d level=%0d got_valid=%0d got_slot=%0d got=%0d expected=%0d",
                         slot, width_log2, height_log2, level,
                         out_valid, out_slot, out_tile_offset, expected);
                $finish;
            end
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        resetn = 1'b1;

        check_offset(2'd0, 4'd6, 4'd5, 4'd0, 18'd45);
        check_offset(2'd1, 4'd6, 4'd5, 4'd1, 18'd13);
        check_offset(2'd2, 4'd6, 4'd5, 4'd2, 18'd5);
        check_offset(2'd3, 4'd6, 4'd5, 4'd5, 18'd1);
        check_offset(2'd0, 4'd11, 4'd11, 4'd0, 18'd87383);
        check_offset(2'd1, 4'd11, 4'd11, 4'd15, 18'h3ffff);

        $display("PASS Fury POT mip offset ROM and slot pipeline");
        $finish;
    end
endmodule
