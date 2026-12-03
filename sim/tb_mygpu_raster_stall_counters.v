`timescale 1ns / 1ps

module tb_mygpu_raster_stall_counters;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg frame_start = 1'b0;
    reg [3:0] perspective_req_valid = 4'd0;
    reg [3:0] perspective_req_ready = 4'd0;
    reg [3:0] perspective_rsp_valid = 4'd0;
    reg [3:0] texture_req_valid = 4'd0;
    reg [3:0] texture_req_ready = 4'd0;
    reg [3:0] texture_rsp_valid = 4'd0;
    reg [3:0] setup_req_valid = 4'd0;
    reg [3:0] setup_req_grant = 4'd0;
    reg [3:0] setup_rsp_valid = 4'd0;
    reg [3:0] setup_rsp_last = 4'd0;

    wire [31:0] perspective_requests;
    wire [31:0] perspective_req_stall_cycles;
    wire [31:0] perspective_rsp_wait_cycles;
    wire [31:0] texture_requests;
    wire [31:0] texture_req_stall_cycles;
    wire [31:0] texture_rsp_wait_cycles;
    wire [31:0] setup_req_stall_cycles;
    wire [31:0] setup_rsp_wait_cycles;

    always #5 clk = ~clk;

    mygpu_raster_stall_counters dut (
        .clk(clk),
        .resetn(resetn),
        .frame_start(frame_start),
        .perspective_req_valid(perspective_req_valid),
        .perspective_req_ready(perspective_req_ready),
        .perspective_rsp_valid(perspective_rsp_valid),
        .texture_req_valid(texture_req_valid),
        .texture_req_ready(texture_req_ready),
        .texture_rsp_valid(texture_rsp_valid),
        .setup_req_valid(setup_req_valid),
        .setup_req_grant(setup_req_grant),
        .setup_rsp_valid(setup_rsp_valid),
        .setup_rsp_last(setup_rsp_last),
        .perspective_requests(perspective_requests),
        .perspective_req_stall_cycles(perspective_req_stall_cycles),
        .perspective_rsp_wait_cycles(perspective_rsp_wait_cycles),
        .texture_requests(texture_requests),
        .texture_req_stall_cycles(texture_req_stall_cycles),
        .texture_rsp_wait_cycles(texture_rsp_wait_cycles),
        .setup_req_stall_cycles(setup_req_stall_cycles),
        .setup_rsp_wait_cycles(setup_rsp_wait_cycles)
    );

    task tick;
        begin
            @(posedge clk);
            #1;
        end
    endtask

    initial begin
        repeat (2) tick();
        resetn = 1'b1;
        frame_start = 1'b1;
        tick();
        frame_start = 1'b0;

        perspective_req_valid = 4'b1111;
        perspective_req_ready = 4'b0101;
        texture_req_valid = 4'b1010;
        texture_req_ready = 4'b0010;
        setup_req_valid = 4'b0011;
        setup_req_grant = 4'b0001;
        tick();

        perspective_req_valid = 4'd0;
        perspective_req_ready = 4'd0;
        texture_req_valid = 4'd0;
        texture_req_ready = 4'd0;
        setup_req_valid = 4'd0;
        setup_req_grant = 4'd0;
        repeat (2) tick();

        perspective_rsp_valid = 4'b0101;
        texture_rsp_valid = 4'b0010;
        setup_rsp_valid = 4'b0001;
        setup_rsp_last = 4'b0001;
        tick();
        perspective_rsp_valid = 4'd0;
        texture_rsp_valid = 4'd0;
        setup_rsp_valid = 4'd0;
        setup_rsp_last = 4'd0;
        tick();

        if (perspective_requests != 32'd2 ||
            perspective_req_stall_cycles != 32'd2 ||
            perspective_rsp_wait_cycles != 32'd6 ||
            texture_requests != 32'd1 ||
            texture_req_stall_cycles != 32'd1 ||
            texture_rsp_wait_cycles != 32'd3 ||
            setup_req_stall_cycles != 32'd1 ||
            setup_rsp_wait_cycles != 32'd3) begin
            $display("FAIL counters p_req=%0d p_stall=%0d p_wait=%0d t_req=%0d t_stall=%0d t_wait=%0d s_stall=%0d s_wait=%0d",
                     perspective_requests, perspective_req_stall_cycles,
                     perspective_rsp_wait_cycles, texture_requests,
                     texture_req_stall_cycles, texture_rsp_wait_cycles,
                     setup_req_stall_cycles, setup_rsp_wait_cycles);
            $finish;
        end

        frame_start = 1'b1;
        tick();
        frame_start = 1'b0;
        if (perspective_requests != 32'd2 ||
            texture_requests != 32'd1) begin
            $display("FAIL frame start reset monotonic counters");
            $finish;
        end

        $display("PASS raster request and response stall counters");
        $finish;
    end

endmodule
