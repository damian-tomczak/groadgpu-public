// The engine keeps its 256-bit stream across the DDR clock boundary. Mailbox
// words share the same fabric, with ownership retained through tagged status.
// reset_async is the common DDR epoch assertion, never PCIe/PERST cancellation.
module taau_read_batch_burst_memory #(
    parameter [32:0] MEMORY_BYTES=33'd1073741824,
    parameter integer TIMEOUT_CYCLES=1000000
)(
    input wire reset_async, s_clk, m_clk,
    input wire s_req_valid, output wire s_req_ready, input wire s_req_write,
    input wire [31:0] s_req_addr, input wire [63:0] s_req_wdata,
    input wire [7:0] s_req_wstrb,
    output wire s_rsp_valid, input wire s_rsp_ready,
    output wire [63:0] s_rsp_rdata, output wire s_rsp_error,
    input wire burst_desc_valid, output wire burst_desc_ready,
    input wire burst_desc_write,
    input wire [31:0] burst_desc_addr, burst_desc_bytes,
    input wire [15:0] burst_desc_tag,
    input wire burst_s_valid, output wire burst_s_ready,
    input wire [255:0] burst_s_data, input wire [31:0] burst_s_keep,
    input wire burst_s_last,
    output wire burst_m_valid, input wire burst_m_ready,
    output wire [255:0] burst_m_data, output wire [31:0] burst_m_keep,
    output wire burst_m_last,
    output wire burst_status_valid, input wire burst_status_ready,
    output wire [3:0] burst_status_code, output wire [15:0] burst_status_tag,
    output wire [31:0] burst_status_bytes,
    input wire m_calib_complete, m_memory_fault,
    output wire s_reset, m_reset, s_online, m_online, s_calib_complete,
    output wire s_fault, m_fault, s_busy, m_busy,
    output wire [28:0] app_addr, output wire [2:0] app_cmd,
    output wire app_en, input wire app_rdy, output wire app_burst,
    output wire [255:0] app_wdf_data, output wire [31:0] app_wdf_mask,
    output wire app_wdf_wren, app_wdf_end, input wire app_wdf_rdy,
    input wire [255:0] app_rd_data,
    input wire app_rd_data_valid, app_rd_data_end
);
    wire word_ready, word_fault, word_busy;
    wire word_desc_valid, word_desc_ready, word_desc_write;
    wire [31:0] word_desc_addr, word_desc_bytes;
    wire [15:0] word_desc_tag;
    wire word_s_valid, word_s_ready, word_s_last;
    wire [255:0] word_s_data;
    wire [31:0] word_s_keep;
    wire word_m_valid, word_m_ready, word_m_last;
    wire [255:0] word_m_data;
    wire [31:0] word_m_keep;
    wire word_status_valid, word_status_ready;
    wire [3:0] word_status_code;
    wire [15:0] word_status_tag;
    wire [31:0] word_status_bytes;
    wire arbiter_fault, arbiter_busy, fabric_fault, fabric_busy;
    wire desc_valid, desc_ready, desc_write;
    wire [31:0] desc_addr, desc_bytes;
    wire [15:0] desc_tag;
    wire write_valid, write_ready, write_last;
    wire [255:0] write_data;
    wire [31:0] write_keep;
    wire read_valid, read_ready, read_last;
    wire [255:0] read_data;
    wire [31:0] read_keep;
    wire status_valid, status_ready;
    wire [3:0] status_code;
    wire [15:0] status_tag;
    wire [31:0] status_bytes;
    wire source_available=s_online && s_calib_complete && !s_fault;

    assign s_req_ready=word_ready && source_available;
    assign s_fault=word_fault || arbiter_fault || fabric_fault;
    assign s_busy=word_busy || arbiter_busy || fabric_busy;

    taau_word_to_burst u_word_adapter(
        .clk(s_clk), .rst(s_reset), .memory_fault(fabric_fault || arbiter_fault),
        .req_valid(s_req_valid && source_available), .req_ready(word_ready),
        .req_write(s_req_write), .req_addr(s_req_addr),
        .req_wdata(s_req_wdata), .req_wstrb(s_req_wstrb),
        .rsp_valid(s_rsp_valid), .rsp_ready(s_rsp_ready),
        .rsp_rdata(s_rsp_rdata), .rsp_error(s_rsp_error),
        .fault(word_fault), .busy(word_busy),
        .desc_valid(word_desc_valid), .desc_ready(word_desc_ready),
        .desc_write(word_desc_write), .desc_addr(word_desc_addr),
        .desc_bytes(word_desc_bytes), .desc_tag(word_desc_tag),
        .s_valid(word_s_valid), .s_ready(word_s_ready), .s_data(word_s_data),
        .s_keep(word_s_keep), .s_last(word_s_last),
        .m_valid(word_m_valid), .m_ready(word_m_ready), .m_data(word_m_data),
        .m_keep(word_m_keep), .m_last(word_m_last),
        .status_valid(word_status_valid), .status_ready(word_status_ready),
        .status_code(word_status_code), .status_tag(word_status_tag),
        .status_bytes(word_status_bytes)
    );

    // Client zero is the legacy word shim, client one the engine stream.
    // The reservation cannot change while descriptor READY is stalled.
    taau_burst_arbiter2 u_arbiter(
        .clk(s_clk), .rst(s_reset), .memory_fault(fabric_fault || word_fault),
        .c_desc_valid({burst_desc_valid,word_desc_valid}),
        .c_desc_ready({burst_desc_ready,word_desc_ready}),
        .c_desc_write({burst_desc_write,word_desc_write}),
        .c_desc_addr({burst_desc_addr,word_desc_addr}),
        .c_desc_bytes({burst_desc_bytes,word_desc_bytes}),
        .c_desc_tag({burst_desc_tag,word_desc_tag}),
        .c_s_valid({burst_s_valid,word_s_valid}),
        .c_s_ready({burst_s_ready,word_s_ready}),
        .c_s_data({burst_s_data,word_s_data}),
        .c_s_keep({burst_s_keep,word_s_keep}),
        .c_s_last({burst_s_last,word_s_last}),
        .c_m_valid({burst_m_valid,word_m_valid}),
        .c_m_ready({burst_m_ready,word_m_ready}),
        .c_m_data({burst_m_data,word_m_data}),
        .c_m_keep({burst_m_keep,word_m_keep}),
        .c_m_last({burst_m_last,word_m_last}),
        .c_status_valid({burst_status_valid,word_status_valid}),
        .c_status_ready({burst_status_ready,word_status_ready}),
        .c_status_code({burst_status_code,word_status_code}),
        .c_status_tag({burst_status_tag,word_status_tag}),
        .c_status_bytes({burst_status_bytes,word_status_bytes}),
        .desc_valid(desc_valid), .desc_ready(desc_ready), .desc_write(desc_write),
        .desc_addr(desc_addr), .desc_bytes(desc_bytes), .desc_tag(desc_tag),
        .s_valid(write_valid), .s_ready(write_ready), .s_data(write_data),
        .s_keep(write_keep), .s_last(write_last),
        .m_valid(read_valid), .m_ready(read_ready), .m_data(read_data),
        .m_keep(read_keep), .m_last(read_last),
        .status_valid(status_valid), .status_ready(status_ready),
        .status_code(status_code), .status_tag(status_tag), .status_bytes(status_bytes),
        .fault(arbiter_fault), .busy(arbiter_busy), .owner_valid(), .owner_index()
    );

    taau_burst_cdc_ddr #(
        .MEMORY_BYTES(MEMORY_BYTES), .MAX_DESC_BYTES(65536),
        .FAST_MEMORY_FALLING_CDC(1),
        .FIFO_DEPTH(4), .TIMEOUT_CYCLES(TIMEOUT_CYCLES)
    ) u_burst(
        .reset_async(reset_async), .s_clk(s_clk), .m_clk(m_clk),
        .desc_valid(desc_valid), .desc_ready(desc_ready), .desc_write(desc_write),
        .desc_addr(desc_addr), .desc_bytes(desc_bytes), .desc_tag(desc_tag),
        .s_valid(write_valid), .s_ready(write_ready), .s_data(write_data),
        .s_keep(write_keep), .s_last(write_last),
        .m_valid(read_valid), .m_ready(read_ready), .m_data(read_data),
        .m_keep(read_keep), .m_last(read_last),
        .status_valid(status_valid), .status_ready(status_ready),
        .status_code(status_code), .status_tag(status_tag), .status_bytes(status_bytes),
        .m_calib_complete(m_calib_complete), .m_memory_fault(m_memory_fault),
        .s_reset(s_reset), .m_reset(m_reset), .s_online(s_online), .m_online(m_online),
        .s_calib_complete(s_calib_complete), .s_fault(fabric_fault), .m_fault(m_fault),
        .s_busy(fabric_busy), .m_busy(m_busy),
        .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en),
        .app_rdy(app_rdy), .app_burst(app_burst),
        .app_wdf_data(app_wdf_data), .app_wdf_mask(app_wdf_mask),
        .app_wdf_wren(app_wdf_wren), .app_wdf_end(app_wdf_end),
        .app_wdf_rdy(app_wdf_rdy), .app_rd_data(app_rd_data),
        .app_rd_data_valid(app_rd_data_valid), .app_rd_data_end(app_rd_data_end)
    );
endmodule
