`timescale 1ns / 1ps

module mygpu_axi_r_skid_buffer #(
    parameter integer ID_WIDTH = 4,
    parameter integer DATA_WIDTH = 128
) (
    input wire clk,
    input wire resetn,
    input wire enable,

    input wire [ID_WIDTH-1:0] s_rid,
    input wire [DATA_WIDTH-1:0] s_rdata,
    input wire [1:0] s_rresp,
    input wire s_rlast,
    input wire s_rvalid,
    output wire s_rready,

    output wire [ID_WIDTH-1:0] m_rid,
    output wire [DATA_WIDTH-1:0] m_rdata,
    output wire [1:0] m_rresp,
    output wire m_rlast,
    output wire m_rvalid,
    input wire m_rready
);

    localparam integer PAYLOAD_WIDTH =
        ID_WIDTH + DATA_WIDTH + 2 + 1;

    wire [PAYLOAD_WIDTH-1:0] response_input =
        {s_rid, s_rdata, s_rresp, s_rlast};
    wire [PAYLOAD_WIDTH-1:0] response_output;
    wire response_input_ready;
    wire response_output_valid;
    wire queue_resetn = resetn && enable;

    // A circular payload store changes only one local read pointer on a pop.
    // The former shifting queue copied the complete spare AXI beat into the
    // head register, putting renderer READY/occupancy on 135 payload CEs.
    // Four payload banks give each quarter of the beat a private pointer mux.
    mygpu_elastic_fifo2 #(
        .WIDTH(PAYLOAD_WIDTH),
        .PAYLOAD_CONTROL_REPLICAS(4),
        .CIRCULAR_PAYLOAD(1)
    ) response_queue (
        .clk(clk),
        .resetn(queue_resetn),
        .s_data(response_input),
        .s_valid(enable && s_rvalid),
        .s_ready(response_input_ready),
        .s_ready_replica(),
        .m_data(response_output),
        .m_valid(response_output_valid),
        .m_ready(enable && m_rready)
    );

    assign s_rready = enable && response_input_ready;
    assign {m_rid, m_rdata, m_rresp, m_rlast} = response_output;
    // Do not gate VALID combinationally with ownership. Disable clears the
    // queue synchronously on the next edge, matching the previous behavior.
    assign m_rvalid = response_output_valid;

endmodule
