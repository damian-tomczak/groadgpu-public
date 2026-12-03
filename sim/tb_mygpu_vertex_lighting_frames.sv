`timescale 1ns/1ps

// Receives each complete operand block emitted by the actual GL1 adapter.
module tb_mygpu_vertex_lighting_frames;
    reg clk = 0, resetn = 0, cfg_we = 0, start = 0;
    reg [7:0] cfg_addr = 0;
    reg [31:0] cfg_wdata = 0;
    wire busy, done;
    wire [31:0] color;
    always #1.25 clk = ~clk;

    mygpu_vertex_lighting dut (
        .clk(clk), .resetn(resetn), .cfg_we(cfg_we), .cfg_addr(cfg_addr),
        .cfg_wdata(cfg_wdata), .start(start), .busy(busy), .done(done), .color(color)
    );

    integer packets, colors, status, words, calls, cycles;
    reg [31:0] value;
    initial begin
        packets = $fopen("packets.hex", "r");
        colors = $fopen("colors.hex", "w");
        if (!packets || !colors)
            $fatal(1, "Cannot open simulation vector files");
        repeat (4) @(negedge clk);
        resetn = 1;
        calls = 0;
        status = $fscanf(packets, "%h", value);
        while (status == 1) begin
            for (words = 0; words < 224; words = words + 1) begin
                if (words != 0) begin
                    if ($fscanf(packets, "%h", value) != 1)
                        $fatal(1, "Truncated packet %0d", calls);
                end
                @(negedge clk);
                cfg_we = 1;
                cfg_addr = words;
                cfg_wdata = value;
            end
            @(negedge clk);
            cfg_we = 0;
            start = 1;
            @(negedge clk);
            start = 0;
            cycles = 0;
            while (done !== 1 && cycles < 1000000) begin
                @(negedge clk);
                cycles = cycles + 1;
            end
            if (done !== 1 || (^color === 1'bx))
                $fatal(1, "Missing result or unknown color at vertex %0d", calls);
            $fdisplay(colors, "%08h", color);
            calls = calls + 1;
            status = $fscanf(packets, "%h", value);
        end
        if (!calls || !$feof(packets))
            $fatal(1, "Empty or malformed lighting vectors");
        $fclose(packets);
        $fclose(colors);
        $display("PASS GL1 lighting packets: %0d", calls);
        $finish;
    end
endmodule
