`timescale 1ns / 1ps

module mygpu_axi_write_target_router #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer ID_WIDTH = 4,
    parameter integer ROUTE_DEPTH = 64
) (
    input wire clk,
    input wire resetn,

    input wire [ID_WIDTH-1:0] s_axi_awid,
    input wire [ADDR_WIDTH-1:0] s_axi_awaddr,
    input wire [7:0] s_axi_awlen,
    input wire [2:0] s_axi_awsize,
    input wire [1:0] s_axi_awburst,
    input wire s_axi_awlock,
    input wire [3:0] s_axi_awcache,
    input wire [2:0] s_axi_awprot,
    input wire [3:0] s_axi_awqos,
    input wire s_axi_awvalid,
    output wire s_axi_awready,

    input wire [DATA_WIDTH-1:0] s_axi_wdata,
    input wire [(DATA_WIDTH/8)-1:0] s_axi_wstrb,
    input wire s_axi_wlast,
    input wire s_axi_wvalid,
    output wire s_axi_wready,

    output wire [ID_WIDTH-1:0] s_axi_bid,
    output wire [1:0] s_axi_bresp,
    output wire s_axi_bvalid,
    input wire s_axi_bready,

    input wire [ID_WIDTH-1:0] s_axi_arid,
    input wire [ADDR_WIDTH-1:0] s_axi_araddr,
    input wire [7:0] s_axi_arlen,
    input wire [2:0] s_axi_arsize,
    input wire [1:0] s_axi_arburst,
    input wire s_axi_arlock,
    input wire [3:0] s_axi_arcache,
    input wire [2:0] s_axi_arprot,
    input wire [3:0] s_axi_arqos,
    input wire s_axi_arvalid,
    output wire s_axi_arready,

    output wire [ID_WIDTH-1:0] s_axi_rid,
    output wire [DATA_WIDTH-1:0] s_axi_rdata,
    output wire [1:0] s_axi_rresp,
    output wire s_axi_rlast,
    output wire s_axi_rvalid,
    input wire s_axi_rready,

    output wire [ID_WIDTH-1:0] ddr_axi_awid,
    output wire [ADDR_WIDTH-1:0] ddr_axi_awaddr,
    output wire [7:0] ddr_axi_awlen,
    output wire [2:0] ddr_axi_awsize,
    output wire [1:0] ddr_axi_awburst,
    output wire ddr_axi_awlock,
    output wire [3:0] ddr_axi_awcache,
    output wire [2:0] ddr_axi_awprot,
    output wire [3:0] ddr_axi_awqos,
    output wire ddr_axi_awvalid,
    input wire ddr_axi_awready,

    output wire [DATA_WIDTH-1:0] ddr_axi_wdata,
    output wire [(DATA_WIDTH/8)-1:0] ddr_axi_wstrb,
    output wire ddr_axi_wlast,
    output wire ddr_axi_wvalid,
    input wire ddr_axi_wready,

    input wire [ID_WIDTH-1:0] ddr_axi_bid,
    input wire [1:0] ddr_axi_bresp,
    input wire ddr_axi_bvalid,
    output wire ddr_axi_bready,

    output wire [ID_WIDTH-1:0] ddr_axi_arid,
    output wire [ADDR_WIDTH-1:0] ddr_axi_araddr,
    output wire [7:0] ddr_axi_arlen,
    output wire [2:0] ddr_axi_arsize,
    output wire [1:0] ddr_axi_arburst,
    output wire ddr_axi_arlock,
    output wire [3:0] ddr_axi_arcache,
    output wire [2:0] ddr_axi_arprot,
    output wire [3:0] ddr_axi_arqos,
    output wire ddr_axi_arvalid,
    input wire ddr_axi_arready,

    input wire [ID_WIDTH-1:0] ddr_axi_rid,
    input wire [DATA_WIDTH-1:0] ddr_axi_rdata,
    input wire [1:0] ddr_axi_rresp,
    input wire ddr_axi_rlast,
    input wire ddr_axi_rvalid,
    output wire ddr_axi_rready,

    output wire [ID_WIDTH-1:0] host_axi_awid,
    output wire [ADDR_WIDTH-1:0] host_axi_awaddr,
    output wire [7:0] host_axi_awlen,
    output wire [2:0] host_axi_awsize,
    output wire [1:0] host_axi_awburst,
    output wire host_axi_awlock,
    output wire [3:0] host_axi_awcache,
    output wire [2:0] host_axi_awprot,
    output wire [3:0] host_axi_awqos,
    output wire host_axi_awvalid,
    input wire host_axi_awready,

    output wire [DATA_WIDTH-1:0] host_axi_wdata,
    output wire [(DATA_WIDTH/8)-1:0] host_axi_wstrb,
    output wire host_axi_wlast,
    output wire host_axi_wvalid,
    input wire host_axi_wready,

    input wire [ID_WIDTH-1:0] host_axi_bid,
    input wire [1:0] host_axi_bresp,
    input wire host_axi_bvalid,
    output wire host_axi_bready,

    output wire [ID_WIDTH-1:0] host_axi_arid,
    output wire [ADDR_WIDTH-1:0] host_axi_araddr,
    output wire [7:0] host_axi_arlen,
    output wire [2:0] host_axi_arsize,
    output wire [1:0] host_axi_arburst,
    output wire host_axi_arlock,
    output wire [3:0] host_axi_arcache,
    output wire [2:0] host_axi_arprot,
    output wire [3:0] host_axi_arqos,
    output wire host_axi_arvalid,
    input wire host_axi_arready,

    input wire [ID_WIDTH-1:0] host_axi_rid,
    input wire [DATA_WIDTH-1:0] host_axi_rdata,
    input wire [1:0] host_axi_rresp,
    input wire host_axi_rlast,
    input wire host_axi_rvalid,
    output wire host_axi_rready
);

    localparam integer PTR_WIDTH = $clog2(ROUTE_DEPTH);
    localparam integer COUNT_WIDTH = $clog2(ROUTE_DEPTH + 1);
    localparam integer ID_COUNT = 1 << ID_WIDTH;

    reg route_is_host [0:ROUTE_DEPTH-1];
    reg [PTR_WIDTH-1:0] aw_write_ptr;
    reg [PTR_WIDTH-1:0] w_read_ptr;
    reg [PTR_WIDTH-1:0] b_read_ptr;
    reg [COUNT_WIDTH-1:0] outstanding_count;
    reg [COUNT_WIDTH-1:0] w_pending_count;
    reg read_route_is_host [0:ID_COUNT-1];
    reg [COUNT_WIDTH-1:0] read_outstanding [0:ID_COUNT-1];
    reg read_response_rr;
    integer read_id;

    wire route_full = outstanding_count == ROUTE_DEPTH;
    wire aw_route_host = s_axi_awaddr[ADDR_WIDTH-1];
    wire selected_awready = aw_route_host ? host_axi_awready :
                                                   ddr_axi_awready;
    wire aw_handshake = s_axi_awvalid && s_axi_awready;

    wire w_route_available = w_pending_count != 0 || aw_handshake;
    wire w_route_host = w_pending_count != 0 ?
        route_is_host[w_read_ptr] : aw_route_host;
    wire selected_wready = w_route_host ? host_axi_wready :
                                                ddr_axi_wready;
    wire w_handshake = s_axi_wvalid && s_axi_wready;
    wire w_burst_done = w_handshake && s_axi_wlast;

    wire b_route_available = outstanding_count != 0;
    wire b_route_host = route_is_host[b_read_ptr];
    wire selected_bvalid = b_route_host ? host_axi_bvalid :
                                                ddr_axi_bvalid;
    wire b_handshake = s_axi_bvalid && s_axi_bready;

    wire ar_route_host = s_axi_araddr[ADDR_WIDTH-1];
    wire ar_route_compatible = read_outstanding[s_axi_arid] == 0 ||
        read_route_is_host[s_axi_arid] == ar_route_host;
    wire ar_route_full = read_outstanding[s_axi_arid] == ROUTE_DEPTH;
    wire selected_arready = ar_route_host ? host_axi_arready :
        ddr_axi_arready;
    wire ar_handshake = s_axi_arvalid && s_axi_arready;

    wire ddr_r_eligible = ddr_axi_rvalid &&
        read_outstanding[ddr_axi_rid] != 0 &&
        !read_route_is_host[ddr_axi_rid];
    wire host_r_eligible = host_axi_rvalid &&
        read_outstanding[host_axi_rid] != 0 &&
        read_route_is_host[host_axi_rid];
    wire select_host_r = host_r_eligible &&
        (!ddr_r_eligible || read_response_rr);
    wire select_ddr_r = ddr_r_eligible && !select_host_r;
    wire r_handshake = s_axi_rvalid && s_axi_rready;
    wire r_last_handshake = r_handshake && s_axi_rlast;

    assign s_axi_awready = !route_full && selected_awready;
    assign ddr_axi_awvalid = s_axi_awvalid && !route_full &&
                             !aw_route_host;
    assign host_axi_awvalid = s_axi_awvalid && !route_full &&
                              aw_route_host;

    assign ddr_axi_awid = s_axi_awid;
    assign host_axi_awid = s_axi_awid;
    assign ddr_axi_awaddr = s_axi_awaddr;
    assign host_axi_awaddr = {1'b0, s_axi_awaddr[ADDR_WIDTH-2:0]};
    assign ddr_axi_awlen = s_axi_awlen;
    assign host_axi_awlen = s_axi_awlen;
    assign ddr_axi_awsize = s_axi_awsize;
    assign host_axi_awsize = s_axi_awsize;
    assign ddr_axi_awburst = s_axi_awburst;
    assign host_axi_awburst = s_axi_awburst;
    assign ddr_axi_awlock = s_axi_awlock;
    assign host_axi_awlock = s_axi_awlock;
    assign ddr_axi_awcache = s_axi_awcache;
    assign host_axi_awcache = s_axi_awcache;
    assign ddr_axi_awprot = s_axi_awprot;
    assign host_axi_awprot = s_axi_awprot;
    assign ddr_axi_awqos = s_axi_awqos;
    assign host_axi_awqos = s_axi_awqos;

    assign s_axi_wready = w_route_available && selected_wready;
    assign ddr_axi_wvalid = s_axi_wvalid && w_route_available &&
                            !w_route_host;
    assign host_axi_wvalid = s_axi_wvalid && w_route_available &&
                             w_route_host;
    assign ddr_axi_wdata = s_axi_wdata;
    assign host_axi_wdata = s_axi_wdata;
    assign ddr_axi_wstrb = s_axi_wstrb;
    assign host_axi_wstrb = s_axi_wstrb;
    assign ddr_axi_wlast = s_axi_wlast;
    assign host_axi_wlast = s_axi_wlast;

    assign s_axi_bvalid = b_route_available && selected_bvalid;
    assign s_axi_bid = b_route_host ? host_axi_bid : ddr_axi_bid;
    assign s_axi_bresp = b_route_host ? host_axi_bresp : ddr_axi_bresp;
    assign ddr_axi_bready = b_route_available && !b_route_host &&
                            s_axi_bready;
    assign host_axi_bready = b_route_available && b_route_host &&
                             s_axi_bready;

    assign s_axi_arready = ar_route_compatible && !ar_route_full &&
        selected_arready;
    assign ddr_axi_arvalid = s_axi_arvalid && ar_route_compatible &&
        !ar_route_full && !ar_route_host;
    assign host_axi_arvalid = s_axi_arvalid && ar_route_compatible &&
        !ar_route_full && ar_route_host;
    assign ddr_axi_arid = s_axi_arid;
    assign host_axi_arid = s_axi_arid;
    assign ddr_axi_araddr = s_axi_araddr;
    assign host_axi_araddr = {1'b0, s_axi_araddr[ADDR_WIDTH-2:0]};
    assign ddr_axi_arlen = s_axi_arlen;
    assign host_axi_arlen = s_axi_arlen;
    assign ddr_axi_arsize = s_axi_arsize;
    assign host_axi_arsize = s_axi_arsize;
    assign ddr_axi_arburst = s_axi_arburst;
    assign host_axi_arburst = s_axi_arburst;
    assign ddr_axi_arlock = s_axi_arlock;
    assign host_axi_arlock = s_axi_arlock;
    assign ddr_axi_arcache = s_axi_arcache;
    assign host_axi_arcache = s_axi_arcache;
    assign ddr_axi_arprot = s_axi_arprot;
    assign host_axi_arprot = s_axi_arprot;
    assign ddr_axi_arqos = s_axi_arqos;
    assign host_axi_arqos = s_axi_arqos;

    assign s_axi_rvalid = select_host_r || select_ddr_r;
    assign s_axi_rid = select_host_r ? host_axi_rid : ddr_axi_rid;
    assign s_axi_rdata = select_host_r ? host_axi_rdata : ddr_axi_rdata;
    assign s_axi_rresp = select_host_r ? host_axi_rresp : ddr_axi_rresp;
    assign s_axi_rlast = select_host_r ? host_axi_rlast : ddr_axi_rlast;
    assign ddr_axi_rready = select_ddr_r && s_axi_rready;
    assign host_axi_rready = select_host_r && s_axi_rready;

    always @(posedge clk) begin
        if (!resetn) begin
            aw_write_ptr <= {PTR_WIDTH{1'b0}};
            w_read_ptr <= {PTR_WIDTH{1'b0}};
            b_read_ptr <= {PTR_WIDTH{1'b0}};
            outstanding_count <= {COUNT_WIDTH{1'b0}};
            w_pending_count <= {COUNT_WIDTH{1'b0}};
            read_response_rr <= 1'b0;
            for (read_id = 0; read_id < ID_COUNT; read_id = read_id + 1) begin
                read_route_is_host[read_id] <= 1'b0;
                read_outstanding[read_id] <= {COUNT_WIDTH{1'b0}};
            end
        end else begin
            case ({aw_handshake, b_handshake})
                2'b10: outstanding_count <= outstanding_count + 1'b1;
                2'b01: outstanding_count <= outstanding_count - 1'b1;
                default: outstanding_count <= outstanding_count;
            endcase
            case ({aw_handshake, w_burst_done})
                2'b10: w_pending_count <= w_pending_count + 1'b1;
                2'b01: w_pending_count <= w_pending_count - 1'b1;
                default: w_pending_count <= w_pending_count;
            endcase

            if (aw_handshake) begin
                route_is_host[aw_write_ptr] <= aw_route_host;
                aw_write_ptr <= aw_write_ptr + 1'b1;
            end
            if (w_burst_done) begin
                w_read_ptr <= w_read_ptr + 1'b1;
            end
            if (b_handshake) begin
                b_read_ptr <= b_read_ptr + 1'b1;
            end

            if (ar_handshake && read_outstanding[s_axi_arid] == 0) begin
                read_route_is_host[s_axi_arid] <= ar_route_host;
            end

            if (ar_handshake && r_last_handshake &&
                s_axi_arid == s_axi_rid) begin
                read_outstanding[s_axi_arid] <=
                    read_outstanding[s_axi_arid];
            end else begin
                if (ar_handshake) begin
                    read_outstanding[s_axi_arid] <=
                        read_outstanding[s_axi_arid] + 1'b1;
                end
                if (r_last_handshake) begin
                    read_outstanding[s_axi_rid] <=
                        read_outstanding[s_axi_rid] - 1'b1;
                end
            end

            if (r_handshake && ddr_r_eligible && host_r_eligible) begin
                read_response_rr <= !read_response_rr;
            end
        end
    end

endmodule
