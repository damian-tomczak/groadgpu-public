`timescale 1ns / 1ps

module tb_mygpu_shared_tmu_cluster;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg flush = 1'b0;
    reg [3:0] lane_req_valid = 4'b0000;
    wire [3:0] lane_req_ready;
    wire [3:0] lane_rsp_valid;
    wire [3:0] lane_rsp_error;
    wire [127:0] lane_rsp_texel0;
    wire [127:0] lane_rsp_texel1;
    wire [127:0] lane_rsp_texel2;
    wire [127:0] lane_rsp_texel3;
    wire [127:0] lane_rsp_debug;

    wire tmu0_mem_read_req;
    wire [63:0] tmu0_mem_read_addr;
    wire tmu0_mem_read_rready;
    reg tmu0_mem_active = 1'b0;
    reg [1:0] tmu0_mem_beat = 2'd0;
    wire tmu1_mem_read_req;
    wire [63:0] tmu1_mem_read_addr;
    wire tmu1_mem_read_rready;
    reg tmu1_mem_active = 1'b0;
    reg [1:0] tmu1_mem_beat = 2'd0;
    wire tmu2_mem_read_req;
    wire [63:0] tmu2_mem_read_addr;
    wire tmu2_mem_read_rready;
    reg tmu2_mem_active = 1'b0;
    reg [1:0] tmu2_mem_beat = 2'd0;
    wire tmu3_mem_read_req;
    wire [63:0] tmu3_mem_read_addr;
    wire tmu3_mem_read_rready;
    reg tmu3_mem_active = 1'b0;
    reg [1:0] tmu3_mem_beat = 2'd0;

    reg [3:0] response_seen = 4'b0000;
    integer accepted = 0;
    integer responses = 0;
    integer cycles = 0;
    integer accepted_this_cycle;
    integer accepted_before_first_response = -1;
    reg four_way_accept_seen = 1'b0;

    wire [127:0] descriptor0 = make_descriptor(64'h8000_0000);
    wire [127:0] descriptor1 = make_descriptor(64'h8000_1000);
    wire [127:0] descriptor2 = make_descriptor(64'h8000_2000);
    wire [127:0] descriptor3 = make_descriptor(64'h8000_3000);

    always #4 clk = ~clk;

    function [127:0] make_descriptor;
        input [63:0] base_addr;
        begin
            make_descriptor = 128'd0;
            make_descriptor[63:0] = base_addr;
            make_descriptor[79:64] = 16'd1;
            make_descriptor[95:80] = 16'd1;
            make_descriptor[103:96] = 8'd1;
        end
    endfunction

    function integer popcount4;
        input [3:0] value;
        begin
            popcount4 = value[0] + value[1] + value[2] + value[3];
        end
    endfunction

    mygpu_shared_tmu_cluster dut (
        .clk(clk),
        .resetn(resetn),
        .flush(flush),
        .lane_req_valid(lane_req_valid),
        .lane_req_ready(lane_req_ready),
        .lane_texture_descriptor(
            {descriptor3, descriptor2, descriptor1, descriptor0}),
        .lane_req_u0(128'd0),
        .lane_req_v0(128'd0),
        .lane_req_u1(128'd0),
        .lane_req_v1(128'd0),
        .lane_req_u2(128'd0),
        .lane_req_v2(128'd0),
        .lane_req_u3(128'd0),
        .lane_req_v3(128'd0),
        .lane_rsp_valid(lane_rsp_valid),
        .lane_rsp_error(lane_rsp_error),
        .lane_rsp_texel0(lane_rsp_texel0),
        .lane_rsp_texel1(lane_rsp_texel1),
        .lane_rsp_texel2(lane_rsp_texel2),
        .lane_rsp_texel3(lane_rsp_texel3),
        .lane_rsp_debug(lane_rsp_debug),
        .tmu0_mem_read_req(tmu0_mem_read_req),
        .tmu0_mem_read_addr(tmu0_mem_read_addr),
        .tmu0_mem_read_grant(tmu0_mem_read_req),
        .tmu0_mem_read_rdata({4{32'hff11_2233}}),
        .tmu0_mem_read_rresp(2'b00),
        .tmu0_mem_read_rvalid(tmu0_mem_active),
        .tmu0_mem_read_rready(tmu0_mem_read_rready),
        .tmu1_mem_read_req(tmu1_mem_read_req),
        .tmu1_mem_read_addr(tmu1_mem_read_addr),
        .tmu1_mem_read_grant(tmu1_mem_read_req),
        .tmu1_mem_read_rdata({4{32'hff44_5566}}),
        .tmu1_mem_read_rresp(2'b00),
        .tmu1_mem_read_rvalid(tmu1_mem_active),
        .tmu1_mem_read_rready(tmu1_mem_read_rready),
        .tmu2_mem_read_req(tmu2_mem_read_req),
        .tmu2_mem_read_addr(tmu2_mem_read_addr),
        .tmu2_mem_read_grant(tmu2_mem_read_req),
        .tmu2_mem_read_rdata({4{32'hff77_8899}}),
        .tmu2_mem_read_rresp(2'b00),
        .tmu2_mem_read_rvalid(tmu2_mem_active),
        .tmu2_mem_read_rready(tmu2_mem_read_rready),
        .tmu3_mem_read_req(tmu3_mem_read_req),
        .tmu3_mem_read_addr(tmu3_mem_read_addr),
        .tmu3_mem_read_grant(tmu3_mem_read_req),
        .tmu3_mem_read_rdata({4{32'hffaa_bbcc}}),
        .tmu3_mem_read_rresp(2'b00),
        .tmu3_mem_read_rvalid(tmu3_mem_active),
        .tmu3_mem_read_rready(tmu3_mem_read_rready),
        .debug_hits(),
        .debug_misses(),
        .debug_fills(),
        .debug_flushes()
    );

    always @(posedge clk) begin
        if (!resetn) begin
            tmu0_mem_active <= 1'b0;
            tmu0_mem_beat <= 2'd0;
            tmu1_mem_active <= 1'b0;
            tmu1_mem_beat <= 2'd0;
            tmu2_mem_active <= 1'b0;
            tmu2_mem_beat <= 2'd0;
            tmu3_mem_active <= 1'b0;
            tmu3_mem_beat <= 2'd0;
        end else begin
            if (tmu0_mem_read_req) begin
                tmu0_mem_active <= 1'b1;
                tmu0_mem_beat <= 2'd0;
            end else if (tmu0_mem_active && tmu0_mem_read_rready) begin
                if (tmu0_mem_beat == 2'd3)
                    tmu0_mem_active <= 1'b0;
                else
                    tmu0_mem_beat <= tmu0_mem_beat + 2'd1;
            end

            if (tmu1_mem_read_req) begin
                tmu1_mem_active <= 1'b1;
                tmu1_mem_beat <= 2'd0;
            end else if (tmu1_mem_active && tmu1_mem_read_rready) begin
                if (tmu1_mem_beat == 2'd3)
                    tmu1_mem_active <= 1'b0;
                else
                    tmu1_mem_beat <= tmu1_mem_beat + 2'd1;
            end

            if (tmu2_mem_read_req) begin
                tmu2_mem_active <= 1'b1;
                tmu2_mem_beat <= 2'd0;
            end else if (tmu2_mem_active && tmu2_mem_read_rready) begin
                if (tmu2_mem_beat == 2'd3)
                    tmu2_mem_active <= 1'b0;
                else
                    tmu2_mem_beat <= tmu2_mem_beat + 2'd1;
            end

            if (tmu3_mem_read_req) begin
                tmu3_mem_active <= 1'b1;
                tmu3_mem_beat <= 2'd0;
            end else if (tmu3_mem_active && tmu3_mem_read_rready) begin
                if (tmu3_mem_beat == 2'd3)
                    tmu3_mem_active <= 1'b0;
                else
                    tmu3_mem_beat <= tmu3_mem_beat + 2'd1;
            end
        end
    end

    always @(posedge clk) begin
        if (resetn) begin
            cycles = cycles + 1;
            accepted_this_cycle = popcount4(
                lane_req_valid & lane_req_ready);
            if (accepted_this_cycle == 4)
                four_way_accept_seen = 1'b1;
            accepted = accepted + accepted_this_cycle;
            lane_req_valid <= lane_req_valid & ~lane_req_ready;

            if (accepted_before_first_response < 0 &&
                lane_rsp_valid != 4'b0000) begin
                accepted_before_first_response = accepted;
                if (accepted_before_first_response != 4) begin
                    $display("FAIL only %0d requests were queued before the first response",
                             accepted_before_first_response);
                    $finish;
                end
            end

            if ((response_seen & lane_rsp_valid) != 4'b0000) begin
                $display("FAIL duplicate response lanes=%b", lane_rsp_valid);
                $finish;
            end
            if ((lane_rsp_valid & lane_rsp_error) != 4'b0000) begin
                $display("FAIL TMU response error lanes=%b",
                         lane_rsp_valid & lane_rsp_error);
                $finish;
            end
            if ((lane_rsp_valid[0] &&
                 lane_rsp_debug[31:0] !== 32'h8400_0000) ||
                (lane_rsp_valid[1] &&
                 lane_rsp_debug[63:32] !== 32'h8400_0000) ||
                (lane_rsp_valid[2] &&
                 lane_rsp_debug[95:64] !== 32'h8400_0000) ||
                (lane_rsp_valid[3] &&
                 lane_rsp_debug[127:96] !== 32'h8400_0000)) begin
                $display("FAIL TMU debug metadata=%h valid=%b",
                         lane_rsp_debug, lane_rsp_valid);
                $finish;
            end
            if (lane_rsp_valid[0] &&
                lane_rsp_texel0[31:0] !== 32'hff11_2233) begin
                $display("FAIL lane0 texel=%h", lane_rsp_texel0[31:0]);
                $finish;
            end
            if (lane_rsp_valid[1] &&
                lane_rsp_texel0[63:32] !== 32'hff44_5566) begin
                $display("FAIL lane1 texel=%h", lane_rsp_texel0[63:32]);
                $finish;
            end
            if (lane_rsp_valid[2] &&
                lane_rsp_texel0[95:64] !== 32'hff77_8899) begin
                $display("FAIL lane2 texel=%h", lane_rsp_texel0[95:64]);
                $finish;
            end
            if (lane_rsp_valid[3] &&
                lane_rsp_texel0[127:96] !== 32'hffaa_bbcc) begin
                $display("FAIL lane3 texel=%h", lane_rsp_texel0[127:96]);
                $finish;
            end
            response_seen <= response_seen | lane_rsp_valid;
            responses = responses + popcount4(lane_rsp_valid);

            if (responses == 4) begin
                if (accepted != 4 || !four_way_accept_seen ||
                    (response_seen | lane_rsp_valid) != 4'b1111) begin
                    $display("FAIL accepted=%0d four_way=%0d seen=%b",
                             accepted, four_way_accept_seen,
                             response_seen | lane_rsp_valid);
                    $finish;
                end
                $display("PASS dedicated 4-lane/4-TMU parallel issue");
                $finish;
            end
            if (cycles > 2000) begin
                $display("FAIL shared TMU timeout accepted=%0d responses=%0d",
                         accepted, responses);
                $finish;
            end
        end
    end

    initial begin
        repeat (4) @(posedge clk);
        @(negedge clk);
        resetn = 1'b1;
        lane_req_valid = 4'b1111;
    end
endmodule
