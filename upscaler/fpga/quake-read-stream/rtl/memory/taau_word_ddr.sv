// Single-outstanding 64-bit byte-addressed port over a Gowin BL8 app port.
// rst MUST reset the DDR controller as well: the app interface cannot cancel
// a request or distinguish a late read from a new memory epoch.
module taau_word_ddr #(
    parameter logic [32:0] MEMORY_BYTES = 33'h040000000,
    parameter integer TIMEOUT_CYCLES = 1000000
)(
    input wire clk, input wire rst, input wire init_calib_complete,
    input wire req_valid, output wire req_ready,
    input wire req_write, input wire [31:0] req_addr,
    input wire [63:0] req_wdata, input wire [7:0] req_wstrb,
    output wire rsp_valid, input wire rsp_ready,
    output reg [63:0] rsp_rdata, output reg rsp_error,
    output wire fault, output wire busy,
    output wire [28:0] app_addr, output wire [2:0] app_cmd,
    output wire app_en, input wire app_rdy, output wire app_burst,
    output wire [255:0] app_wdf_data, output wire [31:0] app_wdf_mask,
    output wire app_wdf_wren, output wire app_wdf_end, input wire app_wdf_rdy,
    input wire [255:0] app_rd_data, input wire app_rd_data_valid,
    input wire app_rd_data_end
);
    localparam [2:0] IDLE=0, DESC=1, WRITE=2, WAIT_STATUS=3, RESPONSE=4;
    reg [2:0] state;
    reg write_op, read_seen, local_fault;
    reg [1:0] lane;
    reg [31:0] burst_addr;
    reg [63:0] write_data, read_data;
    reg [7:0] write_mask;
    wire desc_ready, stream_ready, read_valid, read_last, status_valid;
    wire [255:0] read_beat;
    wire [31:0] read_keep, status_bytes;
    wire [3:0] status_code;
    wire bridge_fault, bridge_busy;
    wire [32:0] word_end = {1'b0, req_addr} + 33'd8;
    wire [32:0] burst_end = {1'b0, req_addr[31:5], 5'b0} + 33'd32;
    wire valid_address = req_addr[2:0] == 0 && word_end <= MEMORY_BYTES &&
                         burst_end <= MEMORY_BYTES && burst_end <= 33'h080000000;
    wire read_ready = state == WAIT_STATUS && !write_op && !read_seen && !local_fault;
    wire [255:0] expanded_data = {192'b0, write_data} << {lane, 6'b0};
    wire [31:0] expanded_keep = {24'b0, write_mask} << {lane, 3'b0};

    assign fault = local_fault || bridge_fault;
    assign busy = state != IDLE || fault;
    assign req_ready = !rst && !fault && state == IDLE;
    assign rsp_valid = !rst && state == RESPONSE;

    frame_dma_ddr #(.MEMORY_BYTES(MEMORY_BYTES), .TIMEOUT_CYCLES(TIMEOUT_CYCLES)) bridge (
        .clk(clk), .rst(rst), .init_calib_complete(init_calib_complete),
        .desc_valid(state == DESC && !local_fault), .desc_ready(desc_ready),
        .desc_write(write_op), .desc_addr(burst_addr), .desc_bytes(32'd32), .desc_tag(16'd0),
        .s_valid(state == WRITE && !local_fault), .s_ready(stream_ready),
        .s_data(expanded_data), .s_keep(expanded_keep), .s_last(1'b1),
        .m_valid(read_valid), .m_ready(read_ready), .m_data(read_beat),
        .m_keep(read_keep), .m_last(read_last),
        .status_valid(status_valid), .status_ready(1'b1), .status_code(status_code),
        .status_tag(), .status_bytes(status_bytes), .fault(bridge_fault), .busy(bridge_busy),
        .app_addr(app_addr), .app_cmd(app_cmd), .app_en(app_en), .app_rdy(app_rdy),
        .app_burst(app_burst), .app_wdf_data(app_wdf_data), .app_wdf_mask(app_wdf_mask),
        .app_wdf_wren(app_wdf_wren), .app_wdf_end(app_wdf_end), .app_wdf_rdy(app_wdf_rdy),
        .app_rd_data(app_rd_data), .app_rd_data_valid(app_rd_data_valid),
        .app_rd_data_end(app_rd_data_end)
    );

    always @(posedge clk) begin
        if (rst) begin
            state <= IDLE; write_op <= 0; read_seen <= 0; local_fault <= 0;
            lane <= 0; burst_addr <= 0; write_data <= 0; write_mask <= 0;
            read_data <= 0; rsp_rdata <= 0; rsp_error <= 0;
        end else begin
            // A response already offered is immutable under backpressure.
            // fault independently invalidates the memory epoch, including
            // calibration loss or unsolicited responses while otherwise idle.
            if (state != IDLE && state != RESPONSE && fault) begin
                state <= RESPONSE; rsp_rdata <= 0; rsp_error <= 1;
            end else case (state)
                IDLE: if (req_valid && req_ready) begin
                    write_op <= req_write; lane <= req_addr[4:3];
                    burst_addr <= {req_addr[31:5], 5'b0};
                    write_data <= req_wdata; write_mask <= req_wstrb;
                    read_seen <= 0; read_data <= 0; rsp_rdata <= 0;
                    rsp_error <= !valid_address;
                    state <= valid_address ? DESC : RESPONSE;
                end
                DESC: if (desc_ready) state <= write_op ? WRITE : WAIT_STATUS;
                WRITE: if (stream_ready) state <= WAIT_STATUS;
                WAIT_STATUS: begin
                    if (read_valid && read_ready) begin
                        read_seen <= 1;
                        read_data <= read_beat >> {lane, 6'b0};
                        if (!read_last || read_keep != 32'hffffffff) local_fault <= 1;
                    end
                    if (status_valid) begin
                        state <= RESPONSE;
                        rsp_error <= status_code != 0 || status_bytes != 32 || (!write_op && !read_seen);
                        rsp_rdata <= write_op ? 64'd0 : read_data;
                        // Unexpected framing is an internal/protocol error;
                        // do not permit subsequent descriptors after it.
                        if (status_code == 0 && (status_bytes != 32 || (!write_op && !read_seen)))
                            local_fault <= 1;
                    end
                end
                RESPONSE: if (rsp_ready) state <= IDLE;
                default: begin
                    local_fault <= 1; rsp_error <= 1; rsp_rdata <= 0; state <= RESPONSE;
                end
            endcase
        end
    end
endmodule
