`timescale 1ns / 1ps

module tb_mygpu_control_read_engine;

    localparam integer ADDR_WIDTH = 64;
    localparam integer DATA_WIDTH = 128;
    localparam integer BANK_COUNT = 8;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg request_valid = 1'b0;
    wire request_ready;
    reg [ADDR_WIDTH-1:0] request_addr = {ADDR_WIDTH{1'b0}};
    wire response_valid;
    reg response_ready = 1'b0;
    wire [DATA_WIDTH-1:0] response_data;
    wire bank_capture;
    wire [ADDR_WIDTH-1:0] bank_addr;
    reg [BANK_COUNT*DATA_WIDTH-1:0] bank_data =
        {BANK_COUNT*DATA_WIDTH{1'b0}};

    reg bank_data_pending = 1'b0;
    reg [2:0] pending_bank = 3'd0;
    reg [7:0] pending_word = 8'd0;
    integer capture_count = 0;
    integer bank_index;
    integer cycle_count = 0;

    always #5 clk = ~clk;

    mygpu_control_read_engine #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .BANK_COUNT(BANK_COUNT)
    ) dut (
        .clk(clk),
        .resetn(resetn),
        .request_valid(request_valid),
        .request_ready(request_ready),
        .request_addr(request_addr),
        .response_valid(response_valid),
        .response_ready(response_ready),
        .response_data(response_data),
        .bank_capture(bank_capture),
        .bank_addr(bank_addr),
        .bank_data(bank_data)
    );

    function [DATA_WIDTH-1:0] expected_data;
        input [2:0] bank;
        input [7:0] word_addr;
        begin
            expected_data = {
                32'hc000_0000 | {29'd0, bank},
                32'hb000_0000 | {24'd0, word_addr},
                32'ha000_0000 | {29'd0, bank},
                32'h9000_0000 | {24'd0, word_addr}
            };
        end
    endfunction

    // Model the banked mux latency: capture the local address, then publish
    // the selected bank data one clock later.
    always @(posedge clk) begin
        cycle_count <= cycle_count + 1;
        if (!resetn) begin
            bank_data_pending <= 1'b0;
            bank_data <= {BANK_COUNT*DATA_WIDTH{1'b0}};
            capture_count <= 0;
        end else begin
            if (bank_data_pending) begin
                for (bank_index = 0; bank_index < BANK_COUNT;
                     bank_index = bank_index + 1) begin
                    if (pending_bank == bank_index[2:0])
                        bank_data[bank_index*DATA_WIDTH +: DATA_WIDTH] <=
                            expected_data(pending_bank, pending_word);
                end
            end
            bank_data_pending <= bank_capture;
            if (bank_capture) begin
                pending_bank <= bank_addr[10:8];
                pending_word <= bank_addr[11:4];
                capture_count <= capture_count + 1;
            end
        end
    end

    task fail;
        input [8*160-1:0] message;
        begin
            $display("FAIL %0s", message);
            $finish;
        end
    endtask

    task issue_and_check;
        input [2:0] bank;
        input [3:0] word_in_bank;
        input integer hold_cycles;
        reg [7:0] full_word;
        reg [DATA_WIDTH-1:0] expected;
        integer wait_cycles;
        integer hold_index;
        begin
            full_word = {1'b0, bank, word_in_bank};
            expected = expected_data(bank, full_word);

            while (!request_ready)
                @(posedge clk);
            request_addr <= {52'd0, full_word, 4'd0};
            request_valid <= 1'b1;
            @(posedge clk);
            request_valid <= 1'b0;
            #1;

            if (request_ready)
                fail("request_ready stayed high after accepting a request");

            wait_cycles = 0;
            while (!response_valid && wait_cycles < 16) begin
                @(posedge clk);
                #1;
                wait_cycles = wait_cycles + 1;
            end
            if (!response_valid)
                fail("response did not arrive");
            if (response_data !== expected)
                fail("response selected the wrong diagnostic bank or word");

            for (hold_index = 0; hold_index < hold_cycles;
                 hold_index = hold_index + 1) begin
                @(posedge clk);
                #1;
                if (!response_valid || response_data !== expected)
                    fail("response changed while backpressured");
                if (request_ready)
                    fail("new request accepted while response was pending");
            end

            response_ready <= 1'b1;
            @(posedge clk);
            response_ready <= 1'b0;
            @(posedge clk);
            #1;
            if (response_valid)
                fail("response_valid did not clear after handshake");
            if (!request_ready)
                fail("engine did not return to idle after response");
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        resetn <= 1'b1;
        @(posedge clk);

        issue_and_check(3'd0, 4'h5, 0);
        issue_and_check(3'd3, 4'ha, 3);
        issue_and_check(3'd7, 4'h2, 1);

        if (capture_count != 3)
            fail("each request must dispatch exactly one bank capture");

        $display("PASS control read engine serializes banked diagnostics");
        $finish;
    end

    initial begin
        #5000;
        fail("simulation timeout");
    end

endmodule
