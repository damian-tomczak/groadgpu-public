// Opt-in mailbox v3:3072B packet/3008B payload. All native PCIe control
// signals remain observations, and the current rowstream engine is unchanged.
module taau_read_batch_live_service #(
    parameter [32:0] MEMORY_BYTES=33'd1073741824,
    parameter integer TIMEOUT_CYCLES=100000000,
    parameter integer FAST_P_CLOCK_FALLING_CDC=0,
    parameter integer DOUBLE_REPLY_BUFFER=1,
    parameter integer REPLY_PREFETCH_ENABLE=1,
    parameter integer ENGINE_BURST_ENABLE=0,
    parameter integer DIRECT_OUTPUT_ENABLE=0,
    parameter integer HOST_BURST_ENABLE=0,
    parameter integer READ_RANGE_ENABLE=0,
    parameter integer READ_STREAM_ENABLE=0,
    parameter integer MEMORY_PROBE_ENABLE=0,
    parameter integer HOST_WIDE_WRITE_ENABLE=0
)(
    input wire sys_clk_p,rst_n,p_clk,p_reset,
    input wire h2c_valid,input wire [63:0] h2c_addr,input wire [31:0] h2c_length_dw,
    input wire c2h_valid,input wire [63:0] c2h_addr,input wire [31:0] c2h_length_dw,
    input wire ram_req_en,input wire [63:0] ram_req_addr,input wire [11:0] ram_req_len,
    input wire [255:0] native_ram_data,input wire native_ram_valid,
    output wire [255:0] ram_reply_data,
    input wire memory_ready,memory_fault,memory_busy,
    output wire mem_req_valid,input wire mem_req_ready,output wire mem_req_write,
    output wire [31:0] mem_req_addr,output wire [63:0] mem_req_wdata,output wire [7:0] mem_req_wstrb,
    input wire mem_rsp_valid,output wire mem_rsp_ready,input wire [63:0] mem_rsp_rdata,input wire mem_rsp_error,
    output wire burst_desc_valid,input wire burst_desc_ready,output wire burst_desc_write,
    output wire [31:0] burst_desc_addr,burst_desc_bytes,output wire [15:0] burst_desc_tag,
    output wire burst_s_valid,input wire burst_s_ready,output wire [255:0] burst_s_data,
    output wire [31:0] burst_s_keep,output wire burst_s_last,
    input wire burst_m_valid,output wire burst_m_ready,input wire [255:0] burst_m_data,
    input wire [31:0] burst_m_keep,input wire burst_m_last,
    input wire burst_status_valid,output wire burst_status_ready,input wire [3:0] burst_status_code,
    input wire [15:0] burst_status_tag,input wire [31:0] burst_status_bytes,
    output wire stream_arm_valid,input wire stream_arm_ready,
    output wire [31:0] stream_arm_addr,stream_arm_bytes,
    input wire stream_done_valid,output wire stream_done_ready,
    input wire [3:0] stream_done_error,input wire [31:0] stream_done_bytes,
    input wire stream_busy,stream_fault,
    output wire stream_header_valid,output wire [511:0] stream_header,
    output wire service_failed
);
    wire board_reset,transport_reset,backend_failed,adapter_fault,backend_idle;
    wire cmd_valid,cmd_ready,done_valid,done_ready;
    wire [15:0] cmd_opcode;
    wire [13:0] cmd_payload_bytes,done_payload_bytes;
    wire [31:0] cmd_ddr_offset,cmd_flags,cmd_arg0,cmd_arg1,cmd_arg2,cmd_arg3;
    wire [31:0] done_error,done_arg0,done_arg1,done_arg2,done_arg3;
    wire [7:0] payload_row_addr,reply_row_addr;
    wire [255:0] payload_row_data,reply_row_data;
    wire [9:0] payload_word_addr,reply_word_addr;
    wire [31:0] payload_word_data,reply_word_data;
    wire reply_row_we,reply_word_we,reply_commit;
    taau_read_batch_packet_service #(
        .TIMEOUT_CYCLES(TIMEOUT_CYCLES),
        .FAST_P_CLOCK_FALLING_CDC(FAST_P_CLOCK_FALLING_CDC),
        .DOUBLE_REPLY_BUFFER(DOUBLE_REPLY_BUFFER),
        .DIRECT_OUTPUT_ENABLE(DIRECT_OUTPUT_ENABLE),.READ_RANGE_ENABLE(READ_RANGE_ENABLE),
        .READ_STREAM_ENABLE(READ_STREAM_ENABLE)
    ) u_packet(
        .sys_clk_p(sys_clk_p),.rst_n(rst_n),.p_clk(p_clk),.p_reset(p_reset),
        .h2c_valid(h2c_valid),.h2c_addr(h2c_addr),.h2c_length_dw(h2c_length_dw),
        .c2h_valid(c2h_valid),.c2h_addr(c2h_addr),.c2h_length_dw(c2h_length_dw),
        .ram_req_en(ram_req_en),.ram_req_addr(ram_req_addr),.ram_req_len(ram_req_len),
        .native_ram_data(native_ram_data),.native_ram_valid(native_ram_valid),.ram_reply_data(ram_reply_data),
        .memory_fault(memory_fault),.backend_failed(backend_failed||adapter_fault),.backend_idle(backend_idle),
        .board_reset(board_reset),.transport_reset(transport_reset),.service_failed(service_failed),
        .cmd_valid(cmd_valid),.cmd_ready(cmd_ready),.cmd_opcode(cmd_opcode),.cmd_payload_bytes(cmd_payload_bytes),
        .cmd_ddr_offset(cmd_ddr_offset),.cmd_flags(cmd_flags),.cmd_arg0(cmd_arg0),.cmd_arg1(cmd_arg1),.cmd_arg2(cmd_arg2),.cmd_arg3(cmd_arg3),
        .payload_read_addr(payload_row_addr),.payload_read_data(payload_row_data),
        .reply_we(reply_row_we),.reply_addr(reply_row_addr),.reply_wdata(reply_row_data),
        .done_valid(done_valid),.done_ready(done_ready),.done_error(done_error),.done_payload_bytes(done_payload_bytes),
        .done_arg0(done_arg0),.done_arg1(done_arg1),.done_arg2(done_arg2),.done_arg3(done_arg3),
        .reply_commit(reply_commit),.stream_header_valid(stream_header_valid),.stream_header(stream_header)
    );
    taau_read_batch_payload_adapter u_payload(
        .clk(sys_clk_p),.rst(board_reset),.transport_reset(transport_reset),.command_start(cmd_valid&&cmd_ready),
        .word_read_addr(payload_word_addr),.word_read_data(payload_word_data),
        .row_read_addr(payload_row_addr),.row_read_data(payload_row_data),
        .word_write_enable(reply_word_we),.word_write_addr(reply_word_addr),.word_write_data(reply_word_data),
        .backend_done_valid(done_valid),.row_write_enable(reply_row_we),.row_write_addr(reply_row_addr),
        .row_write_data(reply_row_data),.fault(adapter_fault)
    );
    taau_read_batch_frame_service #(.MEMORY_BYTES(MEMORY_BYTES),.TIMEOUT_CYCLES(TIMEOUT_CYCLES),
        .PERF_ENABLE(1),.DIRECT_OUTPUT_ENABLE(DIRECT_OUTPUT_ENABLE),.REPLY_PREFETCH_ENABLE(REPLY_PREFETCH_ENABLE),
        .ENGINE_BURST_ENABLE(ENGINE_BURST_ENABLE),.HOST_BURST_ENABLE(HOST_BURST_ENABLE),
        .READ_RANGE_ENABLE(READ_RANGE_ENABLE),.READ_STREAM_ENABLE(READ_STREAM_ENABLE),
        .MEMORY_PROBE_ENABLE(MEMORY_PROBE_ENABLE),
        .HOST_WIDE_WRITE_ENABLE(HOST_WIDE_WRITE_ENABLE)) u_backend(
        .clk(sys_clk_p),.rst(board_reset),.transport_reset(transport_reset),
        .reply_commit(reply_commit),
        .memory_ready(memory_ready),.memory_fault(memory_fault),.memory_busy(memory_busy),
        .cmd_valid(cmd_valid),.cmd_ready(cmd_ready),.cmd_opcode(cmd_opcode),.cmd_payload_bytes(cmd_payload_bytes),
        .cmd_ddr_offset(cmd_ddr_offset),.cmd_flags(cmd_flags),.cmd_arg0(cmd_arg0),.cmd_arg1(cmd_arg1),.cmd_arg2(cmd_arg2),.cmd_arg3(cmd_arg3),
        .payload_read_addr(payload_word_addr),.payload_read_data(payload_word_data),
        .payload_read_row(payload_row_data),
        .reply_we(reply_word_we),.reply_addr(reply_word_addr),.reply_wdata(reply_word_data),
        .done_valid(done_valid),.done_ready(done_ready),.done_error(done_error),.done_payload_bytes(done_payload_bytes),
        .done_arg0(done_arg0),.done_arg1(done_arg1),.done_arg2(done_arg2),.done_arg3(done_arg3),
        .mem_req_valid(mem_req_valid),.mem_req_ready(mem_req_ready),.mem_req_write(mem_req_write),
        .mem_req_addr(mem_req_addr),.mem_req_wdata(mem_req_wdata),.mem_req_wstrb(mem_req_wstrb),
        .mem_rsp_valid(mem_rsp_valid),.mem_rsp_ready(mem_rsp_ready),.mem_rsp_rdata(mem_rsp_rdata),.mem_rsp_error(mem_rsp_error),
        .burst_desc_valid(burst_desc_valid),.burst_desc_ready(burst_desc_ready),.burst_desc_write(burst_desc_write),
        .burst_desc_addr(burst_desc_addr),.burst_desc_bytes(burst_desc_bytes),.burst_desc_tag(burst_desc_tag),
        .burst_s_valid(burst_s_valid),.burst_s_ready(burst_s_ready),.burst_s_data(burst_s_data),
        .burst_s_keep(burst_s_keep),.burst_s_last(burst_s_last),
        .burst_m_valid(burst_m_valid),.burst_m_ready(burst_m_ready),.burst_m_data(burst_m_data),
        .burst_m_keep(burst_m_keep),.burst_m_last(burst_m_last),
        .burst_status_valid(burst_status_valid),.burst_status_ready(burst_status_ready),.burst_status_code(burst_status_code),
        .burst_status_tag(burst_status_tag),.burst_status_bytes(burst_status_bytes),
        .stream_arm_valid(stream_arm_valid),.stream_arm_ready(stream_arm_ready),
        .stream_arm_addr(stream_arm_addr),.stream_arm_bytes(stream_arm_bytes),
        .stream_done_valid(stream_done_valid),.stream_done_ready(stream_done_ready),
        .stream_done_error(stream_done_error),.stream_done_bytes(stream_done_bytes),
        .stream_busy(stream_busy),.stream_fault(stream_fault),
        .backend_idle(backend_idle),.failed(backend_failed)
    );
endmodule
