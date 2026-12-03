`timescale 1ns / 1ps

module tb_mygpu_texture_descriptor_cache;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg flush = 1'b0;
    reg [3:0] lookup_index = 4'd0;
    wire lookup_hit;
    wire [31:0] lookup_data;
    reg write_valid = 1'b0;
    reg [3:0] write_index = 4'd0;
    reg [31:0] write_data = 32'd0;

    always #5 clk = ~clk;

    mygpu_texture_descriptor_cache #(
        .ENTRY_COUNT(4),
        .INDEX_WIDTH(2),
        .TAG_WIDTH(4),
        .DATA_WIDTH(32)
    ) dut (
        .clk(clk),
        .resetn(resetn),
        .flush(flush),
        .lookup_index(lookup_index),
        .lookup_hit(lookup_hit),
        .lookup_data(lookup_data),
        .write_valid(write_valid),
        .write_index(write_index),
        .write_data(write_data)
    );

    task expect_miss;
        input [3:0] index;
        begin
            lookup_index = index;
            #1;
            if (lookup_hit) begin
                $display("FAIL descriptor cache unexpected hit index=%0d",
                         index);
                $finish;
            end
        end
    endtask

    task expect_hit;
        input [3:0] index;
        input [31:0] data;
        begin
            lookup_index = index;
            #1;
            if (!lookup_hit || lookup_data !== data) begin
                $display("FAIL descriptor cache index=%0d hit=%0d data=%08x",
                         index, lookup_hit, lookup_data);
                $finish;
            end
        end
    endtask

    task write_entry;
        input [3:0] index;
        input [31:0] data;
        begin
            @(negedge clk);
            write_index = index;
            write_data = data;
            write_valid = 1'b1;
            @(negedge clk);
            write_valid = 1'b0;
            // write_valid_q commits the sampled payload one cycle later.
            @(negedge clk);
        end
    endtask

    initial begin
        repeat (3) @(negedge clk);
        resetn = 1'b1;
        @(negedge clk);

        expect_miss(4'h2);
        write_entry(4'h2, 32'h1122_3344);
        expect_hit(4'h2, 32'h1122_3344);

        // Same physical slot, different tag, must replace the old entry.
        write_entry(4'h6, 32'ha5a5_5a5a);
        expect_miss(4'h2);
        expect_hit(4'h6, 32'ha5a5_5a5a);

        @(negedge clk);
        flush = 1'b1;
        write_valid = 1'b1;
        write_index = 4'h1;
        write_data = 32'hdead_beef;
        @(negedge clk);
        flush = 1'b0;
        write_valid = 1'b0;
        @(negedge clk);
        expect_miss(4'h1);
        expect_miss(4'h6);

        $display("PASS texture descriptor cache pipelined write and flush");
        $finish;
    end
endmodule
