`timescale 1ns / 1ps

module tb_mygpu_axi_control_cdc #(
    parameter real GPU_HALF_PERIOD_NS = 4.000
);

    localparam integer ADDR_WIDTH = 64;
    localparam integer DATA_WIDTH = 128;
    localparam integer ID_WIDTH = 2;

    reg control_clk = 1'b0;
    reg gpu_clk = 1'b0;
    reg control_resetn = 1'b0;
    reg gpu_resetn = 1'b0;

    always #2.000 control_clk = ~control_clk;
    always #(GPU_HALF_PERIOD_NS) gpu_clk = ~gpu_clk;

    reg [ID_WIDTH-1:0] s_axi_awid = 0;
    reg [ADDR_WIDTH-1:0] s_axi_awaddr = 0;
    reg [7:0] s_axi_awlen = 0;
    reg [2:0] s_axi_awsize = 3'd4;
    reg [1:0] s_axi_awburst = 2'b01;
    reg s_axi_awlock = 0;
    reg [3:0] s_axi_awcache = 0;
    reg [2:0] s_axi_awprot = 0;
    reg [3:0] s_axi_awqos = 0;
    reg s_axi_awvalid = 0;
    wire s_axi_awready;

    reg [DATA_WIDTH-1:0] s_axi_wdata = 0;
    reg [(DATA_WIDTH/8)-1:0] s_axi_wstrb = 0;
    reg s_axi_wlast = 0;
    reg s_axi_wvalid = 0;
    wire s_axi_wready;

    wire [ID_WIDTH-1:0] s_axi_bid;
    wire [1:0] s_axi_bresp;
    wire s_axi_bvalid;
    reg s_axi_bready = 0;

    reg [ID_WIDTH-1:0] s_axi_arid = 0;
    reg [ADDR_WIDTH-1:0] s_axi_araddr = 0;
    reg [7:0] s_axi_arlen = 0;
    reg [2:0] s_axi_arsize = 3'd4;
    reg [1:0] s_axi_arburst = 2'b01;
    reg s_axi_arlock = 0;
    reg [3:0] s_axi_arcache = 0;
    reg [2:0] s_axi_arprot = 0;
    reg [3:0] s_axi_arqos = 0;
    reg s_axi_arvalid = 0;
    wire s_axi_arready;

    wire [ID_WIDTH-1:0] s_axi_rid;
    wire [DATA_WIDTH-1:0] s_axi_rdata;
    wire [1:0] s_axi_rresp;
    wire s_axi_rlast;
    wire s_axi_rvalid;
    reg s_axi_rready = 0;

    wire gpu_write_valid;
    reg gpu_write_ready = 1'b1;
    wire gpu_write_hit;
    wire [ADDR_WIDTH-1:0] gpu_write_addr;
    wire [DATA_WIDTH-1:0] gpu_write_data;
    wire [(DATA_WIDTH/8)-1:0] gpu_write_strb;
    wire gpu_read_request_valid;
    reg gpu_read_request_ready = 1'b1;
    wire [ADDR_WIDTH-1:0] gpu_read_request_addr;
    reg gpu_read_response_valid = 1'b0;
    wire gpu_read_response_ready;
    reg [DATA_WIDTH-1:0] gpu_read_response_data = 0;

    reg [31:0] gpu_register = 32'h1020_3040;
    reg [63:0] pending_read_addr = 0;
    reg [2:0] pending_read_cycles = 0;
    reg pending_read = 1'b0;

    mygpu_axi_control_cdc #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .S_AXI_ID_WIDTH(ID_WIDTH)
    ) dut (
        .control_clk(control_clk),
        .control_resetn(control_resetn),
        .gpu_clk(gpu_clk),
        .gpu_resetn(gpu_resetn),
        .s_axi_awid(s_axi_awid),
        .s_axi_awaddr(s_axi_awaddr),
        .s_axi_awlen(s_axi_awlen),
        .s_axi_awsize(s_axi_awsize),
        .s_axi_awburst(s_axi_awburst),
        .s_axi_awlock(s_axi_awlock),
        .s_axi_awcache(s_axi_awcache),
        .s_axi_awprot(s_axi_awprot),
        .s_axi_awqos(s_axi_awqos),
        .s_axi_awvalid(s_axi_awvalid),
        .s_axi_awready(s_axi_awready),
        .s_axi_wdata(s_axi_wdata),
        .s_axi_wstrb(s_axi_wstrb),
        .s_axi_wlast(s_axi_wlast),
        .s_axi_wvalid(s_axi_wvalid),
        .s_axi_wready(s_axi_wready),
        .s_axi_bid(s_axi_bid),
        .s_axi_bresp(s_axi_bresp),
        .s_axi_bvalid(s_axi_bvalid),
        .s_axi_bready(s_axi_bready),
        .s_axi_arid(s_axi_arid),
        .s_axi_araddr(s_axi_araddr),
        .s_axi_arlen(s_axi_arlen),
        .s_axi_arsize(s_axi_arsize),
        .s_axi_arburst(s_axi_arburst),
        .s_axi_arlock(s_axi_arlock),
        .s_axi_arcache(s_axi_arcache),
        .s_axi_arprot(s_axi_arprot),
        .s_axi_arqos(s_axi_arqos),
        .s_axi_arvalid(s_axi_arvalid),
        .s_axi_arready(s_axi_arready),
        .s_axi_rid(s_axi_rid),
        .s_axi_rdata(s_axi_rdata),
        .s_axi_rresp(s_axi_rresp),
        .s_axi_rlast(s_axi_rlast),
        .s_axi_rvalid(s_axi_rvalid),
        .s_axi_rready(s_axi_rready),
        .gpu_control_write_valid(gpu_write_valid),
        .gpu_control_write_ready(gpu_write_ready),
        .gpu_control_write_hit(gpu_write_hit),
        .gpu_control_write_addr(gpu_write_addr),
        .gpu_control_write_data(gpu_write_data),
        .gpu_control_write_strb(gpu_write_strb),
        .gpu_control_read_request_valid(gpu_read_request_valid),
        .gpu_control_read_request_ready(gpu_read_request_ready),
        .gpu_control_read_request_addr(gpu_read_request_addr),
        .gpu_control_read_response_valid(gpu_read_response_valid),
        .gpu_control_read_response_ready(gpu_read_response_ready),
        .gpu_control_read_response_data(gpu_read_response_data)
    );

    always @(posedge gpu_clk) begin
        if (!gpu_resetn) begin
            gpu_register <= 32'h1020_3040;
            pending_read_addr <= 0;
            pending_read_cycles <= 0;
            pending_read <= 1'b0;
            gpu_read_request_ready <= 1'b1;
            gpu_read_response_valid <= 1'b0;
            gpu_read_response_data <= 0;
        end else begin
            if (gpu_write_valid && gpu_write_ready && gpu_write_hit) begin
                if (gpu_write_strb[0])
                    gpu_register[7:0] <= gpu_write_data[7:0];
                if (gpu_write_strb[1])
                    gpu_register[15:8] <= gpu_write_data[15:8];
                if (gpu_write_strb[2])
                    gpu_register[23:16] <= gpu_write_data[23:16];
                if (gpu_write_strb[3])
                    gpu_register[31:24] <= gpu_write_data[31:24];
            end

            if (gpu_read_request_valid && gpu_read_request_ready) begin
                pending_read_addr <= gpu_read_request_addr;
                pending_read_cycles <= 3;
                pending_read <= 1'b1;
                gpu_read_request_ready <= 1'b0;
            end else if (pending_read_cycles != 0) begin
                pending_read_cycles <= pending_read_cycles - 1'b1;
            end

            if (pending_read && pending_read_cycles == 1) begin
                gpu_read_response_data <= 0;
                case (pending_read_addr[7:4])
                    4'h0: gpu_read_response_data[31:0] <= gpu_register;
                    4'h5: begin
                        gpu_read_response_data[31:0] <= 32'h4750_5535;
                        gpu_read_response_data[63:32] <= 32'h000f_0088;
                    end
                    4'h6: gpu_read_response_data[31:0] <= 32'h0000_0005;
                    default: gpu_read_response_data[31:0] <= 32'hdead_beef;
                endcase
                gpu_read_response_valid <= 1'b1;
                pending_read <= 1'b0;
            end

            if (gpu_read_response_valid && gpu_read_response_ready) begin
                gpu_read_response_valid <= 1'b0;
                gpu_read_request_ready <= 1'b1;
            end
        end
    end

    task axi_write32;
        input [ADDR_WIDTH-1:0] addr;
        input [31:0] data;
        begin
            @(negedge control_clk);
            s_axi_awid = 2'b01;
            s_axi_awaddr = addr;
            s_axi_awlen = 0;
            s_axi_awvalid = 1'b1;
            while (!s_axi_awready) @(negedge control_clk);
            @(negedge control_clk);
            s_axi_awvalid = 1'b0;

            s_axi_wdata = data;
            s_axi_wstrb = 16'h000f;
            s_axi_wlast = 1'b1;
            s_axi_wvalid = 1'b1;
            while (!s_axi_wready) @(negedge control_clk);
            @(negedge control_clk);
            s_axi_wvalid = 1'b0;
            s_axi_wlast = 1'b0;

            s_axi_bready = 1'b1;
            while (!s_axi_bvalid) @(negedge control_clk);
            if (s_axi_bresp != 2'b00 || s_axi_bid != 2'b01)
                $fatal(1, "bad AXI write response");
            @(negedge control_clk);
            s_axi_bready = 1'b0;
        end
    endtask

    task axi_read_start;
        input [ADDR_WIDTH-1:0] addr;
        input [7:0] len;
        begin
            @(negedge control_clk);
            s_axi_arid = 2'b10;
            s_axi_araddr = addr;
            s_axi_arlen = len;
            s_axi_arvalid = 1'b1;
            while (!s_axi_arready) @(negedge control_clk);
            @(negedge control_clk);
            s_axi_arvalid = 1'b0;
        end
    endtask

    task accept_read;
        input [31:0] expected_low;
        input expected_last;
        begin
            while (!s_axi_rvalid) @(negedge control_clk);
            if (s_axi_rresp != 2'b00 || s_axi_rid != 2'b10 ||
                s_axi_rdata[31:0] != expected_low ||
                s_axi_rlast != expected_last) begin
                $fatal(1,
                    "bad AXI read data=%08x last=%0d expected=%08x/%0d",
                    s_axi_rdata[31:0], s_axi_rlast,
                    expected_low, expected_last);
            end
            s_axi_rready = 1'b1;
            @(negedge control_clk);
            s_axi_rready = 1'b0;
        end
    endtask

    integer i;
    reg sixth_write_done = 1'b0;
    initial begin
        #20 control_resetn = 1'b1;
        #17 gpu_resetn = 1'b1;

        repeat (8) @(negedge control_clk);
        axi_read_start(64'h0001_0050, 0);
        while (!s_axi_rvalid) @(negedge control_clk);
        if (s_axi_rdata[63:0] != 64'h000f_0088_4750_5535)
            $fatal(1, "identity CDC failed: %016x", s_axi_rdata[63:0]);
        s_axi_rready = 1'b1;
        @(negedge control_clk);
        s_axi_rready = 1'b0;

        axi_write32(64'h0001_0000, 32'h89ab_cdef);
        repeat (8) @(posedge gpu_clk);
        axi_read_start(64'h0001_0000, 0);
        accept_read(32'h89ab_cdef, 1'b1);

        axi_read_start(64'h0001_0050, 1);
        accept_read(32'h4750_5535, 1'b0);
        accept_read(32'h0000_0005, 1'b1);

        gpu_write_ready = 1'b0;
        // The four-entry memory has one additional registered output slot.
        // Fill all five buffered transactions before checking backpressure.
        for (i = 0; i < 5; i = i + 1)
            axi_write32(64'h0001_0000, 32'h1000_0000 + i);

        fork
            begin
                axi_write32(64'h0001_0000, 32'h5566_7788);
                sixth_write_done = 1'b1;
            end
        join_none
        #80;
        if (sixth_write_done)
            $fatal(1, "write FIFO did not apply backpressure when full");
        gpu_write_ready = 1'b1;
        wait (sixth_write_done);
        repeat (12) @(posedge gpu_clk);
        if (gpu_register != 32'h5566_7788)
            $fatal(1, "ordered write CDC failed: %08x", gpu_register);

        $display("PASS: AXI control CDC preserves identity, bursts, ordering and backpressure");
        $finish;
    end

    initial begin
        #20000;
        $fatal(1, "timeout");
    end

endmodule

module tb_mygpu_axi_control_cdc_stable;
    tb_mygpu_axi_control_cdc #(
        .GPU_HALF_PERIOD_NS(4.000)
    ) testbench();
endmodule

module tb_mygpu_axi_control_cdc_fury;
    tb_mygpu_axi_control_cdc #(
        .GPU_HALF_PERIOD_NS(1.250)
    ) testbench();
endmodule
