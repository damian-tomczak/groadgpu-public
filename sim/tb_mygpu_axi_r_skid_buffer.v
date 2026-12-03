`timescale 1ns / 1ps

module tb_mygpu_axi_r_skid_buffer;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg enable = 1'b0;
    reg [3:0] s_rid = 4'd0;
    reg [127:0] s_rdata = 128'd0;
    reg [1:0] s_rresp = 2'b00;
    reg s_rlast = 1'b0;
    reg s_rvalid = 1'b0;
    wire s_rready;
    wire [3:0] m_rid;
    wire [127:0] m_rdata;
    wire [1:0] m_rresp;
    wire m_rlast;
    wire m_rvalid;
    reg m_rready = 1'b0;

    always #4 clk = ~clk;

    mygpu_axi_r_skid_buffer dut (
        .clk(clk),
        .resetn(resetn),
        .enable(enable),
        .s_rid(s_rid),
        .s_rdata(s_rdata),
        .s_rresp(s_rresp),
        .s_rlast(s_rlast),
        .s_rvalid(s_rvalid),
        .s_rready(s_rready),
        .m_rid(m_rid),
        .m_rdata(m_rdata),
        .m_rresp(m_rresp),
        .m_rlast(m_rlast),
        .m_rvalid(m_rvalid),
        .m_rready(m_rready)
    );

    task check_output;
        input [3:0] expected_id;
        input [31:0] expected_word;
        input expected_last;
        begin
            if (!m_rvalid || m_rid != expected_id ||
                m_rdata[31:0] != expected_word ||
                m_rlast != expected_last || m_rresp != 2'b00) begin
                $display("FAIL skid output valid=%0d id=%0d word=%08x last=%0d",
                         m_rvalid, m_rid, m_rdata[31:0], m_rlast);
                $finish;
            end
        end
    endtask

    initial begin
        repeat (3) @(posedge clk);
        resetn = 1'b1;
        enable = 1'b1;

        @(negedge clk);
        s_rid = 4'd8;
        s_rdata = {96'd0, 32'h1111_0000};
        s_rlast = 1'b0;
        s_rvalid = 1'b1;
        @(posedge clk);
        if (!s_rready) begin
            $display("FAIL skid did not accept first beat");
            $finish;
        end

        @(negedge clk);
        s_rid = 4'd11;
        s_rdata = {96'd0, 32'h2222_0000};
        s_rlast = 1'b1;
        check_output(4'd8, 32'h1111_0000, 1'b0);
        if (!s_rready) begin
            $display("FAIL skid did not accept second buffered beat");
            $finish;
        end
        @(posedge clk);

        @(negedge clk);
        s_rid = 4'd10;
        s_rdata = {96'd0, 32'hdead_beef};
        s_rlast = 1'b0;
        if (s_rready) begin
            $display("FAIL skid accepted a third beat while full");
            $finish;
        end

        m_rready = 1'b1;
        @(posedge clk);
        if (s_rready) begin
            $display("FAIL skid READY changed combinationally with m_rready");
            $finish;
        end

        @(negedge clk);
        check_output(4'd11, 32'h2222_0000, 1'b1);
        if (!s_rready) begin
            $display("FAIL skid did not reopen after registered drain");
            $finish;
        end
        s_rid = 4'd9;
        s_rdata = {96'd0, 32'h3333_0000};
        s_rlast = 1'b0;
        @(posedge clk);

        @(negedge clk);
        check_output(4'd9, 32'h3333_0000, 1'b0);
        s_rvalid = 1'b0;
        @(posedge clk);
        @(negedge clk);
        if (m_rvalid) begin
            $display("FAIL skid did not become empty");
            $finish;
        end

        // Output validity is derived from registered occupancy, not from the
        // combinational ownership input. Disable flushes on the next edge.
        m_rready = 1'b0;
        s_rid = 4'd7;
        s_rdata = {96'd0, 32'h4444_0000};
        s_rlast = 1'b1;
        s_rvalid = 1'b1;
        @(posedge clk);
        @(negedge clk);
        check_output(4'd7, 32'h4444_0000, 1'b1);
        enable = 1'b0;
        #1;
        if (!m_rvalid) begin
            $display("FAIL skid output valid depends combinationally on enable");
            $finish;
        end
        @(posedge clk);
        @(negedge clk);
        if (s_rready || m_rvalid) begin
            $display("FAIL disabled skid was active");
            $finish;
        end

        $display("PASS AXI R skid buffer backpressure and RID switching");
        $finish;
    end
endmodule
