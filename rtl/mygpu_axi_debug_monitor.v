module mygpu_axi_debug_monitor #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer ID_WIDTH = 4
) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 MON_CLK CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF MON_AXI, ASSOCIATED_RESET mon_resetn" *)
    input wire mon_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 MON_RESETN RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input wire mon_resetn,

    (* X_INTERFACE_MODE = "monitor slave" *)
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI AWADDR" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME MON_AXI, PROTOCOL AXI4, DATA_WIDTH 128, HAS_BURST 1, HAS_WSTRB 1, HAS_BRESP 1, HAS_RRESP 1, READ_WRITE_MODE READ_WRITE" *)
    input wire [ADDR_WIDTH-1:0] mon_axi_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI AWID" *)
    input wire [ID_WIDTH-1:0] mon_axi_awid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI AWLEN" *)
    input wire [7:0] mon_axi_awlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI AWSIZE" *)
    input wire [2:0] mon_axi_awsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI AWBURST" *)
    input wire [1:0] mon_axi_awburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI AWPROT" *)
    input wire [2:0] mon_axi_awprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI AWVALID" *)
    input wire mon_axi_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI AWREADY" *)
    input wire mon_axi_awready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI WVALID" *)
    input wire mon_axi_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI WDATA" *)
    input wire [127:0] mon_axi_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI WSTRB" *)
    input wire [15:0] mon_axi_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI WREADY" *)
    input wire mon_axi_wready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI WLAST" *)
    input wire mon_axi_wlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI BRESP" *)
    input wire [1:0] mon_axi_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI BID" *)
    input wire [ID_WIDTH-1:0] mon_axi_bid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI BVALID" *)
    input wire mon_axi_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI BREADY" *)
    input wire mon_axi_bready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI ARADDR" *)
    input wire [ADDR_WIDTH-1:0] mon_axi_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI ARID" *)
    input wire [ID_WIDTH-1:0] mon_axi_arid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI ARLEN" *)
    input wire [7:0] mon_axi_arlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI ARSIZE" *)
    input wire [2:0] mon_axi_arsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI ARBURST" *)
    input wire [1:0] mon_axi_arburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI ARPROT" *)
    input wire [2:0] mon_axi_arprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI ARVALID" *)
    input wire mon_axi_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI ARREADY" *)
    input wire mon_axi_arready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI RRESP" *)
    input wire [1:0] mon_axi_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI RID" *)
    input wire [ID_WIDTH-1:0] mon_axi_rid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI RDATA" *)
    input wire [127:0] mon_axi_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI RVALID" *)
    input wire mon_axi_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI RREADY" *)
    input wire mon_axi_rready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 MON_AXI RLAST" *)
    input wire mon_axi_rlast,

    (* X_INTERFACE_IGNORE = "true" *) output wire [511:0] stats
);

    reg [31:0] sticky;
    reg [31:0] aw_count;
    reg [31:0] w_count;
    reg [31:0] b_count;
    reg [31:0] ar_count;
    reg [31:0] r_count;
    reg [31:0] aw_stall_cycles;
    reg [31:0] w_stall_cycles;
    reg [31:0] b_stall_cycles;
    reg [31:0] ar_stall_cycles;
    reg [31:0] r_stall_cycles;
    reg [ADDR_WIDTH-1:0] last_awaddr;
    reg [ADDR_WIDTH-1:0] last_araddr;

    wire aw_fire = mon_axi_awvalid && mon_axi_awready;
    wire w_fire = mon_axi_wvalid && mon_axi_wready;
    wire b_fire = mon_axi_bvalid && mon_axi_bready;
    wire ar_fire = mon_axi_arvalid && mon_axi_arready;
    wire r_fire = mon_axi_rvalid && mon_axi_rready;
    wire unused_payload = ^{
        mon_axi_awprot,
        mon_axi_awid,
        mon_axi_awlen,
        mon_axi_awsize,
        mon_axi_awburst,
        mon_axi_wdata,
        mon_axi_wstrb,
        mon_axi_arprot,
        mon_axi_bid,
        mon_axi_arid,
        mon_axi_arlen,
        mon_axi_arsize,
        mon_axi_arburst,
        mon_axi_rdata,
        mon_axi_rid
    };

    wire [31:0] current = {
        17'b0,
        (mon_axi_rvalid && (mon_axi_rresp != 2'b00)),
        (mon_axi_bvalid && (mon_axi_bresp != 2'b00)),
        mon_axi_rlast,
        mon_axi_rready,
        mon_axi_rvalid,
        mon_axi_arready,
        mon_axi_arvalid,
        mon_axi_bready,
        mon_axi_bvalid,
        mon_axi_wlast,
        mon_axi_wready,
        mon_axi_wvalid,
        mon_axi_awready,
        mon_axi_awvalid,
        mon_resetn
    };

    wire [63:0] last_awaddr_64 = last_awaddr;
    wire [63:0] last_araddr_64 = last_araddr;

    assign stats[31:0] = current;
    assign stats[63:32] = sticky;
    assign stats[95:64] = aw_count;
    assign stats[127:96] = w_count;
    assign stats[159:128] = b_count;
    assign stats[191:160] = ar_count;
    assign stats[223:192] = r_count;
    assign stats[255:224] = aw_stall_cycles;
    assign stats[287:256] = w_stall_cycles;
    assign stats[319:288] = b_stall_cycles;
    assign stats[351:320] = ar_stall_cycles;
    assign stats[383:352] = r_stall_cycles;
    assign stats[415:384] = last_awaddr_64[31:0];
    assign stats[447:416] = last_awaddr_64[63:32];
    assign stats[479:448] = last_araddr_64[31:0];
    assign stats[511:480] = last_araddr_64[63:32];

    always @(posedge mon_clk) begin
        if (!mon_resetn) begin
            sticky <= 32'h0000_0000;
            aw_count <= 32'h0000_0000;
            w_count <= 32'h0000_0000;
            b_count <= 32'h0000_0000;
            ar_count <= 32'h0000_0000;
            r_count <= 32'h0000_0000;
            aw_stall_cycles <= 32'h0000_0000;
            w_stall_cycles <= 32'h0000_0000;
            b_stall_cycles <= 32'h0000_0000;
            ar_stall_cycles <= 32'h0000_0000;
            r_stall_cycles <= 32'h0000_0000;
            last_awaddr <= {ADDR_WIDTH{1'b0}};
            last_araddr <= {ADDR_WIDTH{1'b0}};
        end else begin
            sticky <= sticky | {
                13'b0,
                (mon_axi_rvalid && !mon_axi_rready),
                (mon_axi_arvalid && !mon_axi_arready),
                (mon_axi_bvalid && !mon_axi_bready),
                (mon_axi_wvalid && !mon_axi_wready),
                (mon_axi_awvalid && !mon_axi_awready),
                (r_fire && (mon_axi_rresp != 2'b00)),
                (b_fire && (mon_axi_bresp != 2'b00)),
                (r_fire && mon_axi_rlast),
                (w_fire && mon_axi_wlast),
                r_fire,
                mon_axi_rvalid,
                ar_fire,
                mon_axi_arvalid,
                b_fire,
                mon_axi_bvalid,
                w_fire,
                mon_axi_wvalid,
                aw_fire,
                mon_axi_awvalid
            };

            if (aw_fire) begin
                aw_count <= aw_count + 1'b1;
                last_awaddr <= mon_axi_awaddr;
            end
            if (w_fire) begin
                w_count <= w_count + 1'b1;
            end
            if (b_fire) begin
                b_count <= b_count + 1'b1;
            end
            if (ar_fire) begin
                ar_count <= ar_count + 1'b1;
                last_araddr <= mon_axi_araddr;
            end
            if (r_fire) begin
                r_count <= r_count + 1'b1;
            end
            if (mon_axi_awvalid && !mon_axi_awready) begin
                aw_stall_cycles <= aw_stall_cycles + 1'b1;
            end
            if (mon_axi_wvalid && !mon_axi_wready) begin
                w_stall_cycles <= w_stall_cycles + 1'b1;
            end
            if (mon_axi_bvalid && !mon_axi_bready) begin
                b_stall_cycles <= b_stall_cycles + 1'b1;
            end
            if (mon_axi_arvalid && !mon_axi_arready) begin
                ar_stall_cycles <= ar_stall_cycles + 1'b1;
            end
            if (mon_axi_rvalid && !mon_axi_rready) begin
                r_stall_cycles <= r_stall_cycles + 1'b1;
            end
        end
    end

endmodule
