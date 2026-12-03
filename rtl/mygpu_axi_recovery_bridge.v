`timescale 1ns / 1ps
// This boundary is reset only with the DDR/AXI fabric, never by GPU recovery.
// Accepted AXI work is drained before the isolated GPU may be reset.
module mygpu_axi_recovery_bridge #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer ID_WIDTH = 4,
    parameter integer MAX_OUTSTANDING = 32
) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 CLK CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF S_AXI:M_AXI, ASSOCIATED_RESET resetn" *)
    input wire clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 RESETN RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input wire resetn,
    input wire isolate,
    output wire drained,
    output reg fault,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWID" *)
    input wire [ID_WIDTH-1:0] s_axi_awid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWADDR" *)
    input wire [ADDR_WIDTH-1:0] s_axi_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWLEN" *)
    input wire [8-1:0] s_axi_awlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWSIZE" *)
    input wire [3-1:0] s_axi_awsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWBURST" *)
    input wire [2-1:0] s_axi_awburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWLOCK" *)
    input wire s_axi_awlock,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWCACHE" *)
    input wire [4-1:0] s_axi_awcache,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWPROT" *)
    input wire [3-1:0] s_axi_awprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWQOS" *)
    input wire [4-1:0] s_axi_awqos,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWVALID" *)
    input wire s_axi_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWREADY" *)
    output wire s_axi_awready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WDATA" *)
    input wire [DATA_WIDTH-1:0] s_axi_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WSTRB" *)
    input wire [DATA_WIDTH/8-1:0] s_axi_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WLAST" *)
    input wire s_axi_wlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WVALID" *)
    input wire s_axi_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WREADY" *)
    output wire s_axi_wready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BID" *)
    output wire [ID_WIDTH-1:0] s_axi_bid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BRESP" *)
    output wire [2-1:0] s_axi_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BVALID" *)
    output wire s_axi_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BREADY" *)
    input wire s_axi_bready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARID" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME S_AXI, NUM_READ_OUTSTANDING 32, NUM_WRITE_OUTSTANDING 32, NUM_READ_THREADS 16, NUM_WRITE_THREADS 16, DATA_WIDTH 128, PROTOCOL AXI4, ID_WIDTH 4, ADDR_WIDTH 64, HAS_BURST 1, HAS_LOCK 1, HAS_PROT 1, HAS_CACHE 1, HAS_QOS 1, HAS_REGION 0, HAS_WSTRB 1, HAS_BRESP 1, HAS_RRESP 1, SUPPORTS_NARROW_BURST 1, READ_WRITE_MODE READ_WRITE" *)
    input wire [ID_WIDTH-1:0] s_axi_arid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARADDR" *)
    input wire [ADDR_WIDTH-1:0] s_axi_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARLEN" *)
    input wire [8-1:0] s_axi_arlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARSIZE" *)
    input wire [3-1:0] s_axi_arsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARBURST" *)
    input wire [2-1:0] s_axi_arburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARLOCK" *)
    input wire s_axi_arlock,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARCACHE" *)
    input wire [4-1:0] s_axi_arcache,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARPROT" *)
    input wire [3-1:0] s_axi_arprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARQOS" *)
    input wire [4-1:0] s_axi_arqos,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARVALID" *)
    input wire s_axi_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARREADY" *)
    output wire s_axi_arready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RID" *)
    output wire [ID_WIDTH-1:0] s_axi_rid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RDATA" *)
    output wire [DATA_WIDTH-1:0] s_axi_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RRESP" *)
    output wire [2-1:0] s_axi_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RLAST" *)
    output wire s_axi_rlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RVALID" *)
    output wire s_axi_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RREADY" *)
    input wire s_axi_rready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWID" *)
    output wire [ID_WIDTH-1:0] m_axi_awid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWADDR" *)
    output wire [ADDR_WIDTH-1:0] m_axi_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWLEN" *)
    output wire [8-1:0] m_axi_awlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWSIZE" *)
    output wire [3-1:0] m_axi_awsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWBURST" *)
    output wire [2-1:0] m_axi_awburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWLOCK" *)
    output wire m_axi_awlock,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWCACHE" *)
    output wire [4-1:0] m_axi_awcache,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWPROT" *)
    output wire [3-1:0] m_axi_awprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWQOS" *)
    output wire [4-1:0] m_axi_awqos,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWVALID" *)
    output wire m_axi_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWREADY" *)
    input wire m_axi_awready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WDATA" *)
    output wire [DATA_WIDTH-1:0] m_axi_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WSTRB" *)
    output wire [DATA_WIDTH/8-1:0] m_axi_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WLAST" *)
    output wire m_axi_wlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WVALID" *)
    output wire m_axi_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WREADY" *)
    input wire m_axi_wready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BID" *)
    input wire [ID_WIDTH-1:0] m_axi_bid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BRESP" *)
    input wire [2-1:0] m_axi_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BVALID" *)
    input wire m_axi_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BREADY" *)
    output wire m_axi_bready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARID" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME M_AXI, NUM_READ_OUTSTANDING 32, NUM_WRITE_OUTSTANDING 32, NUM_READ_THREADS 16, NUM_WRITE_THREADS 16, DATA_WIDTH 128, PROTOCOL AXI4, ID_WIDTH 4, ADDR_WIDTH 64, HAS_BURST 1, HAS_LOCK 1, HAS_PROT 1, HAS_CACHE 1, HAS_QOS 1, HAS_REGION 0, HAS_WSTRB 1, HAS_BRESP 1, HAS_RRESP 1, SUPPORTS_NARROW_BURST 1, READ_WRITE_MODE READ_WRITE" *)
    output wire [ID_WIDTH-1:0] m_axi_arid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARADDR" *)
    output wire [ADDR_WIDTH-1:0] m_axi_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARLEN" *)
    output wire [8-1:0] m_axi_arlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARSIZE" *)
    output wire [3-1:0] m_axi_arsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARBURST" *)
    output wire [2-1:0] m_axi_arburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARLOCK" *)
    output wire m_axi_arlock,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARCACHE" *)
    output wire [4-1:0] m_axi_arcache,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARPROT" *)
    output wire [3-1:0] m_axi_arprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARQOS" *)
    output wire [4-1:0] m_axi_arqos,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARVALID" *)
    output wire m_axi_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARREADY" *)
    input wire m_axi_arready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RID" *)
    input wire [ID_WIDTH-1:0] m_axi_rid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RDATA" *)
    input wire [DATA_WIDTH-1:0] m_axi_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RRESP" *)
    input wire [2-1:0] m_axi_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RLAST" *)
    input wire m_axi_rlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RVALID" *)
    input wire m_axi_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RREADY" *)
    output wire m_axi_rready
);

    localparam integer PTR_WIDTH = (MAX_OUTSTANDING > 1) ? $clog2(MAX_OUTSTANDING) : 1;
    localparam integer COUNT_WIDTH = $clog2(MAX_OUTSTANDING + 1);
    localparam integer ID_COUNT = 1 << ID_WIDTH;
    localparam integer ADDRESS_PAYLOAD = ID_WIDTH + ADDR_WIDTH + 8 + 3 + 2 + 1 + 4 + 3 + 4;
    wire blocked = isolate || fault;
    reg aw_valid, ar_valid, w_valid;
    reg [ADDRESS_PAYLOAD-1:0] aw_payload, ar_payload;
    reg [DATA_WIDTH-1:0] w_data;
    reg [DATA_WIDTH/8-1:0] w_strb;
    reg w_last;
    reg [ID_WIDTH-1:0] w_id;
    reg [COUNT_WIDTH-1:0] writes_outstanding, reads_outstanding;

    // Write data is ordered globally in AXI4 (there is no WID).
    // A queue entry is retired when its last beat enters the holding register;
    // that register and the B credits still prevent premature drained.
    reg [7:0] write_len [0:MAX_OUTSTANDING-1];
    reg [ID_WIDTH-1:0] write_id [0:MAX_OUTSTANDING-1];
    reg [PTR_WIDTH-1:0] write_head, write_tail;
    reg [COUNT_WIDTH-1:0] write_count;
    reg [COUNT_WIDTH-1:0] b_credits [0:ID_COUNT-1];

    // R bursts may interleave across IDs. Each ID owns a local length FIFO
    // and an active remaining-beat register; R never rewrites queued lengths.
    // A shared outstanding limit still bounds the total across all IDs.
    wire [ID_COUNT-1:0] read_credit_by_id, read_retire_by_id, read_fault_by_id;

    function [PTR_WIDTH-1:0] next_ptr;
        input [PTR_WIDTH-1:0] ptr;
        begin
            next_ptr = (ptr == MAX_OUTSTANDING-1) ? 0 : ptr + 1'b1;
        end
    endfunction

    assign {m_axi_awid, m_axi_awaddr, m_axi_awlen, m_axi_awsize,
            m_axi_awburst, m_axi_awlock, m_axi_awcache, m_axi_awprot,
            m_axi_awqos} = aw_payload;
    assign {m_axi_arid, m_axi_araddr, m_axi_arlen, m_axi_arsize,
            m_axi_arburst, m_axi_arlock, m_axi_arcache, m_axi_arprot,
            m_axi_arqos} = ar_payload;
    assign m_axi_awvalid = aw_valid && resetn;
    assign m_axi_arvalid = ar_valid && resetn;
    // The pending address slot reserves one outstanding credit. This also
    // prevents accepting a 33rd request while DDR stalls the 32nd address.
    assign s_axi_awready = resetn && !blocked && (!aw_valid || m_axi_awready) &&
                          (writes_outstanding + {1'b0, aw_valid} < MAX_OUTSTANDING);
    assign s_axi_arready = resetn && !blocked && (!ar_valid || m_axi_arready) &&
                          (reads_outstanding + {1'b0, ar_valid} < MAX_OUTSTANDING);
    wire aw_push = m_axi_awvalid && m_axi_awready;
    wire ar_push = m_axi_arvalid && m_axi_arready;
    wire w_fire = m_axi_wvalid && m_axi_wready;
    wire w_complete = w_fire && w_last;
    wire w_space = !w_valid || m_axi_wready;
    assign s_axi_wready = resetn && !blocked && w_space && (write_count != 0);
    wire w_load = resetn && w_space && (write_count != 0) &&
                  (blocked || s_axi_wvalid);
    wire w_finish_load = w_load && (write_len[write_head] == 0);
    assign m_axi_wdata = w_data;
    assign m_axi_wstrb = w_strb;
    assign m_axi_wlast = w_last;
    assign m_axi_wvalid = w_valid && resetn;

    assign s_axi_bid = m_axi_bid;
    assign s_axi_bresp = m_axi_bresp;
    assign s_axi_bvalid = resetn && !blocked && m_axi_bvalid;
    assign m_axi_bready = resetn && (blocked || s_axi_bready);
    wire b_fire = m_axi_bvalid && m_axi_bready;
    // A response coincident with acceptance of the final W beat is allowed.
    wire b_has_credit = (b_credits[m_axi_bid] != 0) ||
                        (w_complete && w_id == m_axi_bid);
    wire b_retire = b_fire && b_has_credit;

    assign s_axi_rid = m_axi_rid;
    assign s_axi_rdata = m_axi_rdata;
    assign s_axi_rresp = m_axi_rresp;
    assign s_axi_rlast = m_axi_rlast;
    assign s_axi_rvalid = resetn && !blocked && m_axi_rvalid;
    assign m_axi_rready = resetn && (blocked || s_axi_rready);
    wire r_fire = m_axi_rvalid && m_axi_rready;
    wire r_has_credit = |read_credit_by_id;
    wire r_retire = |read_retire_by_id;

    genvar rid;
    generate for (rid = 0; rid < ID_COUNT; rid = rid + 1) begin : read_bank
        // The active burst is held outside this FIFO. Only waiting bursts
        // occupy it, so its head directly addresses the next active length.
        // One AR-only write port permits distributed RAM inference and avoids
        // a global 512-entry read/decrement/write path at 400 MHz.
        (* ram_style = "distributed" *) reg [7:0] queued_len [0:MAX_OUTSTANDING-1];
        reg [PTR_WIDTH-1:0] head, tail;
        reg [COUNT_WIDTH-1:0] count;
        reg [7:0] remaining;
        wire push = ar_push && m_axi_arid == rid;
        wire selected = m_axi_rid == rid;
        wire occupied = count != 0;
        wire credit = occupied || push;
        wire expected_last = occupied ? (remaining == 0) : (m_axi_arlen == 0);
        wire beat = r_fire && selected && credit;
        wire retire = beat && expected_last;
        wire pop_queued = retire && count > 1;
        wire push_queued = push && occupied && !(retire && count == 1);

        assign read_credit_by_id[rid] = selected && credit;
        assign read_retire_by_id[rid] = retire;
        assign read_fault_by_id[rid] = beat && (m_axi_rlast != expected_last);

        // No reset on the RAM: count and pointers determine valid entries.
        always @(posedge clk) begin
            if (resetn && push_queued)
                queued_len[tail] <= m_axi_arlen;
        end
        always @(posedge clk) begin
            if (!resetn) begin
                head <= 0;
                tail <= 0;
                count <= 0;
                remaining <= 0;
            end else begin
                if (push_queued) tail <= next_ptr(tail);
                if (pop_queued) head <= next_ptr(head);
                case ({push, retire})
                    2'b10: count <= count + 1'b1;
                    2'b01: count <= count - 1'b1;
                    default: ;
                endcase
                if (occupied) begin
                    if (beat) begin
                        if (!expected_last)
                            remaining <= remaining - 1'b1;
                        else if (count > 1)
                            remaining <= queued_len[head];
                        else if (push)
                            // Last old burst retires as its successor arrives.
                            remaining <= m_axi_arlen;
                    end
                end else if (push) begin
                    // Also handle a zero-latency first R on the AR handshake.
                    remaining <= (beat && !expected_last) ?
                                 m_axi_arlen - 1'b1 : m_axi_arlen;
                end
            end
        end
    end endgenerate

    assign drained = resetn && isolate && !fault && !aw_valid && !ar_valid &&
                     !w_valid && write_count == 0 &&
                     writes_outstanding == 0 && reads_outstanding == 0 &&
                     !m_axi_bvalid && !m_axi_rvalid;

    integer i;
    always @(posedge clk) begin
        if (!resetn) begin
            fault <= 1'b0;
            aw_valid <= 1'b0;
            ar_valid <= 1'b0;
            w_valid <= 1'b0;
            aw_payload <= 0;
            ar_payload <= 0;
            w_data <= 0;
            w_strb <= 0;
            w_last <= 0;
            w_id <= 0;
            writes_outstanding <= 0;
            reads_outstanding <= 0;
            write_head <= 0;
            write_tail <= 0;
            write_count <= 0;
            for (i = 0; i < ID_COUNT; i = i + 1) begin
                b_credits[i] <= 0;
            end
        end else begin
            if (s_axi_awvalid && s_axi_awready) begin
                aw_valid <= 1'b1;
                aw_payload <= {s_axi_awid, s_axi_awaddr, s_axi_awlen, s_axi_awsize,
                               s_axi_awburst, s_axi_awlock, s_axi_awcache,
                               s_axi_awprot, s_axi_awqos};
            end else if (aw_push) aw_valid <= 1'b0;
            if (s_axi_arvalid && s_axi_arready) begin
                ar_valid <= 1'b1;
                ar_payload <= {s_axi_arid, s_axi_araddr, s_axi_arlen, s_axi_arsize,
                               s_axi_arburst, s_axi_arlock, s_axi_arcache,
                               s_axi_arprot, s_axi_arqos};
            end else if (ar_push) ar_valid <= 1'b0;

            if (aw_push) begin
                write_len[write_tail] <= m_axi_awlen;
                write_id[write_tail] <= m_axi_awid;
                write_tail <= next_ptr(write_tail);
            end
            if (w_load) begin
                w_valid <= 1'b1;
                w_data <= blocked ? {DATA_WIDTH{1'b0}} : s_axi_wdata;
                w_strb <= blocked ? {(DATA_WIDTH/8){1'b0}} : s_axi_wstrb;
                w_last <= write_len[write_head] == 0;
                w_id <= write_id[write_head];
                if (!blocked && s_axi_wlast != (write_len[write_head] == 0))
                    fault <= 1'b1;
                if (w_finish_load) write_head <= next_ptr(write_head);
                else write_len[write_head] <= write_len[write_head] - 1'b1;
            end else if (w_fire) w_valid <= 1'b0;
            case ({aw_push, w_finish_load})
                2'b10: write_count <= write_count + 1'b1;
                2'b01: write_count <= write_count - 1'b1;
                default: ;
            endcase
            case ({aw_push, b_retire})
                2'b10: writes_outstanding <= writes_outstanding + 1'b1;
                2'b01: writes_outstanding <= writes_outstanding - 1'b1;
                default: ;
            endcase
            case ({ar_push, r_retire})
                2'b10: reads_outstanding <= reads_outstanding + 1'b1;
                2'b01: reads_outstanding <= reads_outstanding - 1'b1;
                default: ;
            endcase
            if (b_fire && !b_has_credit) fault <= 1'b1;
            if ((r_fire && !r_has_credit) || (|read_fault_by_id))
                fault <= 1'b1;
            for (i = 0; i < ID_COUNT; i = i + 1) begin
                case ({w_complete && w_id == i, b_retire && m_axi_bid == i})
                    2'b10: b_credits[i] <= b_credits[i] + 1'b1;
                    2'b01: b_credits[i] <= b_credits[i] - 1'b1;
                    default: ;
                endcase
            end
        end
    end
endmodule
