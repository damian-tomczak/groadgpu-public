`timescale 1ns / 1ps

module tb_mygpu_geometry_trace_writer;

    localparam [63:0] VERTEX_BASE = 64'h0000_0000_90a0_0000;
    localparam [63:0] PRIMITIVE_BASE = 64'h0000_0000_90c0_0000;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg frame_start = 1'b0;
    reg start = 1'b0;
    reg [255:0] header = 256'd0;
    reg [255:0] vertex0 = 256'd0;
    reg [255:0] vertex1 = 256'd0;
    reg [255:0] vertex2 = 256'd0;
    wire busy;
    wire done;
    wire error;
    wire [1:0] error_resp;
    wire [3:0] awid;
    wire [63:0] awaddr;
    wire [7:0] awlen;
    wire [2:0] awsize;
    wire [1:0] awburst;
    wire awlock;
    wire [3:0] awcache;
    wire [2:0] awprot;
    wire [3:0] awqos;
    wire awvalid;
    wire awready;
    wire [127:0] wdata;
    wire [15:0] wstrb;
    wire wlast;
    wire wvalid;
    wire wready;
    reg [1:0] bresp = 2'b00;
    reg bvalid = 1'b0;
    wire bready;

    reg [7:0] cycle_count = 8'd0;
    reg write_active = 1'b0;
    reg [3:0] active_transaction = 4'd0;
    reg [3:0] aw_count = 4'd0;
    reg [5:0] w_count = 6'd0;
    reg [2:0] response_delay = 3'd0;
    reg inject_next_b_error = 1'b0;
    reg [63:0] captured_awaddr [0:7];
    reg [7:0] captured_awlen [0:7];
    reg [127:0] captured_wdata [0:31];
    reg [3:0] captured_wtxn [0:31];

    always #5 clk = ~clk;

    assign awready = !write_active && !bvalid && cycle_count[0];
    assign wready = write_active && cycle_count[1:0] != 2'b00;

    mygpu_geometry_trace_writer dut (
        .clk(clk),
        .resetn(resetn),
        .frame_start(frame_start),
        .start(start),
        .header(header),
        .vertex0(vertex0),
        .vertex1(vertex1),
        .vertex2(vertex2),
        .busy(busy),
        .done(done),
        .error(error),
        .error_resp(error_resp),
        .m_axi_awid(awid),
        .m_axi_awaddr(awaddr),
        .m_axi_awlen(awlen),
        .m_axi_awsize(awsize),
        .m_axi_awburst(awburst),
        .m_axi_awlock(awlock),
        .m_axi_awcache(awcache),
        .m_axi_awprot(awprot),
        .m_axi_awqos(awqos),
        .m_axi_awvalid(awvalid),
        .m_axi_awready(awready),
        .m_axi_wdata(wdata),
        .m_axi_wstrb(wstrb),
        .m_axi_wlast(wlast),
        .m_axi_wvalid(wvalid),
        .m_axi_wready(wready),
        .m_axi_bresp(bresp),
        .m_axi_bvalid(bvalid),
        .m_axi_bready(bready)
    );

    always @(posedge clk) begin
        cycle_count <= cycle_count + 8'd1;

        if (awvalid && awready) begin
            captured_awaddr[aw_count] <= awaddr;
            captured_awlen[aw_count] <= awlen;
            active_transaction <= aw_count;
            aw_count <= aw_count + 4'd1;
            write_active <= 1'b1;
        end

        if (wvalid && wready) begin
            captured_wdata[w_count] <= wdata;
            captured_wtxn[w_count] <= active_transaction;
            w_count <= w_count + 6'd1;
            if (wstrb != 16'hffff)
                fail("writer emitted a partial byte strobe");
            if (wlast) begin
                write_active <= 1'b0;
                response_delay <= 3'd3;
            end
        end

        if (response_delay != 3'd0) begin
            response_delay <= response_delay - 3'd1;
            if (response_delay == 3'd1) begin
                bresp <= inject_next_b_error ? 2'b10 : 2'b00;
                bvalid <= 1'b1;
                inject_next_b_error <= 1'b0;
            end
        end
        if (bvalid && bready)
            bvalid <= 1'b0;
    end

    task fail;
        input [8*160-1:0] message;
        begin
            $display("FAIL %0s", message);
            $finish;
        end
    endtask

    task pulse_frame_start;
        begin
            @(negedge clk);
            frame_start <= 1'b1;
            @(negedge clk);
            frame_start <= 1'b0;
        end
    endtask

    task pulse_start;
        begin
            @(negedge clk);
            start <= 1'b1;
            @(negedge clk);
            start <= 1'b0;
        end
    endtask

    task wait_for_done;
        integer cycles;
        begin
            cycles = 0;
            while (!done && cycles < 200) begin
                @(posedge clk);
                #1;
                cycles = cycles + 1;
            end
            if (!done)
                fail("geometry trace writer timed out");
        end
    endtask

    task check_word;
        input integer index;
        input [3:0] transaction;
        input [127:0] expected;
        begin
            if (captured_wtxn[index] !== transaction ||
                captured_wdata[index] !== expected)
                fail("captured AXI W beat differs from trace record");
        end
    endtask

    reg [127:0] expected_primitive0;
    reg [127:0] expected_primitive1;

    initial begin
        repeat (5) @(posedge clk);
        resetn <= 1'b1;
        @(posedge clk);

        header[31:0] = 32'ha1b2_c3d4;
        header[54:32] = 23'h55a5a5;
        header[55] = 1'b1;
        header[67:56] = 12'h345;
        vertex0 = 256'h00112233445566778899aabbccddeeff0123456789abcdef1122334455667788;
        vertex1 = 256'h102132435465768798a9bacbdcedfe0f89abcdef012345677766554433221100;
        vertex2 = 256'hffeeddccbbaa99887766554433221100fedcba98765432100123456789abcdef;
        expected_primitive0 = {
            {9'd0, header[54:48], header[67:56], 3'd0, header[55]},
            header[31:0], header[47:32], 16'd2, 16'd1, 16'd0
        };

        pulse_frame_start();
        pulse_start();
        wait_for_done();
        if (error || error_resp != 2'b00)
            fail("first trace record unexpectedly failed");
        if (aw_count != 4'd2 || w_count != 6'd7)
            fail("first trace record used an unexpected AXI transaction count");
        if (captured_awaddr[0] !== VERTEX_BASE ||
            captured_awlen[0] !== 8'd5 ||
            captured_awaddr[1] !== PRIMITIVE_BASE ||
            captured_awlen[1] !== 8'd0)
            fail("first trace record used an unexpected DDR address");
        check_word(0, 4'd0, vertex0[127:0]);
        check_word(1, 4'd0, vertex0[255:128]);
        check_word(2, 4'd0, vertex1[127:0]);
        check_word(3, 4'd0, vertex1[255:128]);
        check_word(4, 4'd0, vertex2[127:0]);
        check_word(5, 4'd0, vertex2[255:128]);
        check_word(6, 4'd1, expected_primitive0);

        header[31:0] = 32'h1020_3040;
        expected_primitive1 = {
            {9'd0, header[54:48], header[67:56], 3'd0, header[55]},
            header[31:0], header[47:32], 16'd5, 16'd4, 16'd3
        };
        pulse_start();
        wait_for_done();
        if (error || captured_awaddr[2] !== VERTEX_BASE + 64'd96 ||
            captured_awaddr[3] !== PRIMITIVE_BASE + 64'd16)
            fail("second trace record did not advance its DDR arrays");
        check_word(13, 4'd3, expected_primitive1);

        pulse_frame_start();
        inject_next_b_error <= 1'b1;
        pulse_start();
        wait_for_done();
        if (!error || error_resp != 2'b10)
            fail("AXI write response error was not propagated");

        if (awid != 4'd0 || awsize != 3'd4 || awburst != 2'b01 ||
            awlock != 1'b0 || awcache != 4'b0011 || awprot != 3'b000 ||
            awqos != 4'b0000)
            fail("AXI write attributes changed");

        $display("PASS geometry trace writer stores accepted post-clip tokens and propagates AXI errors");
        $finish;
    end

    initial begin
        #10000;
        fail("simulation timeout");
    end

endmodule
