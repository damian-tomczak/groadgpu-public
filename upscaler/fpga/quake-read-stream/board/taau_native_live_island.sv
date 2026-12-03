// Live host-fed TAAU beside the preserved1D35 native PCIe.
// PCIe reset/status never resets or gates the independent DDR controller.
module taau_read_batch_burst_island #(
    parameter logic [32:0] MEMORY_BYTES=33'h040000000,
    parameter integer BIST_TIMEOUT_CYCLES=1000000,
    parameter integer CALIBRATION_TIMEOUT_REF_CYCLES=100000000
)(
    input wire sys_clk_p,rst_n,p_clk,p_reset,
    input wire h2c_valid,c2h_valid,
    input wire [63:0] h2c_addr,c2h_addr,
    input wire [31:0] h2c_length_dw,c2h_length_dw,
    input wire [7:0] c2h_tag,
    input wire native_run,native_link,native_c2h_enable,native_queue_full,native_queue_empty,native_idle,
    output wire stream_native_valid,output wire [63:0] stream_native_addr,
    output wire [31:0] stream_native_length_dw,output wire [7:0] stream_native_tag,
    input wire ram_req_en,
    input wire [63:0] ram_req_addr,
    input wire [11:0] ram_req_len,
    input wire [255:0] native_ram_data,
    input wire native_ram_valid,
    output wire [255:0] ram_reply_data,
    output wire [2:0] ddr_status_led,
    output wire [14:0] ddr_addr,
    output wire [2:0] ddr_bank,
    output wire ddr_cs,ddr_ras,ddr_cas,ddr_we,
    output wire ddr_ck,ddr_ck_n,ddr_cke,ddr_odt,ddr_reset_n,
    output wire [3:0] ddr_dm,
    inout wire [31:0] ddr_dq,
    inout wire [3:0] ddr_dqs,ddr_dqs_n
);
    wire pll_lock, memory_clk, pll_stop, app_clk;
    wire controller_reset, controller_reset_n, app_reset, app_reset_request_async;
    wire calibrated;
    // Preserve the manufacturer's PLL_STOP feedback. It controls the DDR
    // memory clock only; PCIe uses its original, separate PLL/divider/reset.
    Independent_DDR_PLL u_ddr_pll (
        .lock(pll_lock), .clkout0(), .clkout1(), .clkout2(memory_clk),
        .clkin(sys_clk_p), .reset(1'b0),
        .enclk0(1'b1), .enclk1(1'b1), .enclk2(pll_stop)
    );
    taau_reset_control u_reset (
        .ref_clk(sys_clk_p), .app_clk(app_clk),
        .external_reset_n(rst_n), .pll_lock(pll_lock),
        .controller_reset(controller_reset),
        .controller_reset_n(controller_reset_n), .app_reset(app_reset),
        .app_reset_request_async(app_reset_request_async)
    );

    wire [28:0] app_addr,t_addr;
    wire [2:0] app_cmd,t_cmd;
    wire app_en,app_rdy,app_burst,app_wdf_wren,app_wdf_end,app_wdf_rdy;
    wire [255:0] app_wdf_data,app_rd_data;
    wire [31:0] app_wdf_mask;
    wire app_rd_data_valid,app_rd_data_end;
    wire t_en,t_burst,t_wren,t_end;
    wire [255:0] t_data;
    wire [31:0] t_mask;
    wire cdc_memory_fault;
    // The engine and word shim share one DDR owner; autonomous BIST is absent.
    wire taau_owner=1'b1;
    assign app_addr=t_addr;
    assign app_cmd=t_cmd;
    assign app_en=t_en&&!cdc_memory_fault;
    assign app_burst=t_burst;
    assign app_wdf_data=t_data;
    assign app_wdf_mask=t_mask;
    assign app_wdf_wren=t_wren&&!cdc_memory_fault;
    assign app_wdf_end=t_end;
    (* ASYNC_REG="TRUE" *) reg [2:0] board_release=0;
    always @(posedge sys_clk_p or negedge rst_n)
        if(!rst_n)board_release<=0;
        else board_release<={board_release[1:0],1'b1};
    wire board_reset=!board_release[2];
    // Use the common assertion request, not the DDR-user-clock release FF.
    // The burst fabric releases once per domain from the common DDR request.
    wire word_reset_async=app_reset_request_async;
    wire word_source_reset,word_memory_reset,source_online,memory_online;
    wire source_calibrated,source_fault,source_busy,memory_busy;
    wire req_valid,req_ready,req_write,rsp_valid,rsp_ready,rsp_error;
    wire [31:0] req_addr;
    wire [63:0] req_wdata,rsp_rdata;
    wire [7:0] req_wstrb;
    wire burst_desc_valid,burst_desc_ready,burst_desc_write;
    wire [31:0] burst_desc_addr,burst_desc_bytes;
    wire [15:0] burst_desc_tag;
    wire burst_s_valid,burst_s_ready,burst_s_last;
    wire [255:0] burst_s_data;
    wire [31:0] burst_s_keep;
    wire burst_m_valid,burst_m_ready,burst_m_last;
    wire [255:0] burst_m_data;
    wire [31:0] burst_m_keep;
    wire burst_status_valid,burst_status_ready;
    wire [3:0] burst_status_code;
    wire [15:0] burst_status_tag;
    wire [31:0] burst_status_bytes;
    wire word_memory_fault=1'b0;
    taau_read_batch_burst_memory #(
        .MEMORY_BYTES(MEMORY_BYTES),.TIMEOUT_CYCLES(BIST_TIMEOUT_CYCLES)
    ) u_memory (
        .reset_async(word_reset_async),.s_clk(sys_clk_p),.m_clk(app_clk),
        .s_req_valid(req_valid),.s_req_ready(req_ready),.s_req_write(req_write),
        .s_req_addr(req_addr),.s_req_wdata(req_wdata),.s_req_wstrb(req_wstrb),
        .s_rsp_valid(rsp_valid),.s_rsp_ready(rsp_ready),.s_rsp_rdata(rsp_rdata),.s_rsp_error(rsp_error),
        .m_calib_complete(calibrated && !app_reset && taau_owner),.m_memory_fault(1'b0),
        .s_reset(word_source_reset),.m_reset(word_memory_reset),
        .s_online(source_online),.m_online(memory_online),.s_calib_complete(source_calibrated),
        .s_fault(source_fault),.m_fault(cdc_memory_fault),.s_busy(source_busy),.m_busy(memory_busy),
        .app_addr(t_addr),.app_cmd(t_cmd),.app_en(t_en),.app_rdy(app_rdy && taau_owner && !cdc_memory_fault),
        .app_burst(t_burst),.app_wdf_data(t_data),.app_wdf_mask(t_mask),
        .app_wdf_wren(t_wren),.app_wdf_end(t_end),.app_wdf_rdy(app_wdf_rdy && taau_owner && !cdc_memory_fault),
        .app_rd_data(app_rd_data),.app_rd_data_valid(app_rd_data_valid && taau_owner),
        .app_rd_data_end(app_rd_data_end),
        .burst_desc_valid(burst_desc_valid),.burst_desc_ready(burst_desc_ready),
        .burst_desc_write(burst_desc_write),.burst_desc_addr(burst_desc_addr),
        .burst_desc_bytes(burst_desc_bytes),.burst_desc_tag(burst_desc_tag),
        .burst_s_valid(burst_s_valid),.burst_s_ready(burst_s_ready),.burst_s_data(burst_s_data),
        .burst_s_keep(burst_s_keep),.burst_s_last(burst_s_last),
        .burst_m_valid(burst_m_valid),.burst_m_ready(burst_m_ready),.burst_m_data(burst_m_data),
        .burst_m_keep(burst_m_keep),.burst_m_last(burst_m_last),
        .burst_status_valid(burst_status_valid),.burst_status_ready(burst_status_ready),
        .burst_status_code(burst_status_code),.burst_status_tag(burst_status_tag),
        .burst_status_bytes(burst_status_bytes)
    );
    D3_400 u_ddr3 (
        .clk(sys_clk_p), .memory_clk(memory_clk), .pll_lock(pll_lock),
        .pll_stop(pll_stop), .rst_n(controller_reset_n),
        .clk_out(app_clk), .ddr_rst(controller_reset), .init_calib_complete(calibrated),
        .cmd_ready(app_rdy), .cmd(app_cmd), .cmd_en(app_en), .addr(app_addr),
        .wr_data_rdy(app_wdf_rdy), .wr_data(app_wdf_data), .wr_data_en(app_wdf_wren),
        .wr_data_end(app_wdf_end), .wr_data_mask(app_wdf_mask),
        .rd_data(app_rd_data), .rd_data_valid(app_rd_data_valid), .rd_data_end(app_rd_data_end),
        .sr_req(1'b0), .ref_req(1'b0), .sr_ack(), .ref_ack(), .burst(app_burst),
        .O_ddr_addr(ddr_addr), .O_ddr_ba(ddr_bank), .O_ddr_cs_n(ddr_cs),
        .O_ddr_ras_n(ddr_ras), .O_ddr_cas_n(ddr_cas), .O_ddr_we_n(ddr_we),
        .O_ddr_clk(ddr_ck), .O_ddr_clk_n(ddr_ck_n), .O_ddr_cke(ddr_cke),
        .O_ddr_odt(ddr_odt), .O_ddr_reset_n(ddr_reset_n), .O_ddr_dqm(ddr_dm),
        .IO_ddr_dq(ddr_dq), .IO_ddr_dqs(ddr_dqs), .IO_ddr_dqs_n(ddr_dqs_n)
    );
    // Publish DDR-user status on the falling edge before the board-clock
    // synchronizer. Reset must remain observable when app_clk is stopped.
    // Memory faults are sticky within the DDR epoch, so a stopped-high clock
    // can defer fault publication until the next falling edge without losing it.
    (* syn_preserve=1 *) reg [2:0] memory_status_falling=3'b100;
    always @(negedge app_clk or posedge app_reset or negedge rst_n)
        if (!rst_n || app_reset) memory_status_falling<=3'b100;
        else memory_status_falling<={1'b0,calibrated,word_memory_fault||cdc_memory_fault};

    (* ASYNC_REG="TRUE" *) reg [4:0] status_meta=0, status_sync=0;
    reg lock_seen=0, calibration_seen=0, island_failed=0;
    reg [31:0] calibration_watchdog=0;
    always @(posedge sys_clk_p or negedge rst_n) begin
        if (!rst_n) begin
            status_meta<=0; status_sync<=0;
            lock_seen<=0; calibration_seen<=0; island_failed<=0;
            calibration_watchdog<=0;
        end else begin
            status_meta<={memory_status_falling[2],pll_lock,
                memory_status_falling[1],1'b0,memory_status_falling[0]};
            status_sync<=status_meta;
            if (status_sync[3]) lock_seen<=1;
            if (status_sync[2]) calibration_seen<=1;
            // Calibration observed on the deadline wins over the timeout.
            if (!calibration_seen&&!status_sync[2]) begin
                if (calibration_watchdog>=CALIBRATION_TIMEOUT_REF_CYCLES-1)
                    island_failed<=1;
                else calibration_watchdog<=calibration_watchdog+1'b1;
            end
            // reference_release holds controller_reset_n low for three board
            // clocks even after a short PLL loss; do not rely on sampling the
            // raw PLL drop. app_reset similarly stretches DDR-only resets.
            if (status_sync[0] || (lock_seen&&!status_sync[3]) ||
                ((calibration_seen||status_sync[2])&&
                 (!controller_reset_n||!status_sync[2]||status_sync[4])))
                island_failed<=1;
        end
    end
    // A used untagged DDR epoch cannot be silently reused after local reset.
    reg word_epoch_used=0,word_epoch_failed=0;
    always @(posedge sys_clk_p or negedge rst_n)begin
        if(!rst_n)begin word_epoch_used<=0;word_epoch_failed<=0;end
        else begin
            if((req_valid&&req_ready)||(burst_desc_valid&&burst_desc_ready))word_epoch_used<=1;
            if(word_epoch_used&&(word_source_reset||!source_online||!source_calibrated||source_fault))
                word_epoch_failed<=1;
        end
    end
    wire stream_arm_valid,stream_arm_ready,stream_done_valid,stream_done_ready;
    wire stream_busy,stream_fault,stream_header_valid;
    wire [31:0] stream_arm_addr,stream_arm_bytes,stream_done_bytes;
    wire [3:0] stream_done_error;
    wire [511:0] stream_header;
    wire mailbox_c2h_valid,mailbox_ram_req_en;
    wire [255:0] mailbox_ram_reply_data;
    wire service_desc_valid,service_desc_ready,service_desc_write;
    wire [31:0] service_desc_addr,service_desc_bytes;
    wire [15:0] service_desc_tag;
    wire service_s_valid,service_s_ready,service_s_last;
    wire [255:0] service_s_data,service_m_data;
    wire [31:0] service_s_keep,service_m_keep;
    wire service_m_valid,service_m_ready,service_m_last;
    wire service_status_valid,service_status_ready;
    wire [3:0] service_status_code;
    wire [15:0] service_status_tag;
    wire [31:0] service_status_bytes;
    wire service_failed;
    taau_read_batch_live_service #(.MEMORY_BYTES(MEMORY_BYTES),.TIMEOUT_CYCLES(BIST_TIMEOUT_CYCLES),
        .FAST_P_CLOCK_FALLING_CDC(1),.ENGINE_BURST_ENABLE(1),.DIRECT_OUTPUT_ENABLE(1),.HOST_BURST_ENABLE(1),.READ_RANGE_ENABLE(1),.DOUBLE_REPLY_BUFFER(1),.REPLY_PREFETCH_ENABLE(0),.MEMORY_PROBE_ENABLE(0),.READ_STREAM_ENABLE(1),.HOST_WIDE_WRITE_ENABLE(1)) u_service (
        .sys_clk_p(sys_clk_p),.rst_n(rst_n),.p_clk(p_clk),.p_reset(p_reset),
        .h2c_valid(h2c_valid),.h2c_addr(h2c_addr),.h2c_length_dw(h2c_length_dw),
        .c2h_valid(mailbox_c2h_valid),.c2h_addr(c2h_addr),.c2h_length_dw(c2h_length_dw),
        .ram_req_en(mailbox_ram_req_en),.ram_req_addr(ram_req_addr),.ram_req_len(ram_req_len),
        .native_ram_data(native_ram_data),.native_ram_valid(native_ram_valid),.ram_reply_data(mailbox_ram_reply_data),
        .memory_ready(source_online&&source_calibrated&&!word_source_reset&&!source_fault&&!island_failed&&!word_epoch_failed),
        .memory_fault(source_fault||island_failed||word_epoch_failed),.memory_busy(source_busy),
        .mem_req_valid(req_valid),.mem_req_ready(req_ready),.mem_req_write(req_write),
        .mem_req_addr(req_addr),.mem_req_wdata(req_wdata),.mem_req_wstrb(req_wstrb),
        .mem_rsp_valid(rsp_valid),.mem_rsp_ready(rsp_ready),.mem_rsp_rdata(rsp_rdata),.mem_rsp_error(rsp_error),
        .burst_desc_valid(service_desc_valid),.burst_desc_ready(service_desc_ready),
        .burst_desc_write(service_desc_write),.burst_desc_addr(service_desc_addr),
        .burst_desc_bytes(service_desc_bytes),.burst_desc_tag(service_desc_tag),
        .burst_s_valid(service_s_valid),.burst_s_ready(service_s_ready),.burst_s_data(service_s_data),
        .burst_s_keep(service_s_keep),.burst_s_last(service_s_last),
        .burst_m_valid(service_m_valid),.burst_m_ready(service_m_ready),.burst_m_data(service_m_data),
        .burst_m_keep(service_m_keep),.burst_m_last(service_m_last),
        .burst_status_valid(service_status_valid),.burst_status_ready(service_status_ready),
        .burst_status_code(service_status_code),.burst_status_tag(service_status_tag),
        .burst_status_bytes(service_status_bytes),
        .stream_arm_valid(stream_arm_valid),
        .stream_arm_ready(stream_arm_ready),
        .stream_arm_addr(stream_arm_addr),
        .stream_arm_bytes(stream_arm_bytes),
        .stream_done_valid(stream_done_valid),
        .stream_done_ready(stream_done_ready),
        .stream_done_error(stream_done_error),
        .stream_done_bytes(stream_done_bytes),
        .stream_busy(stream_busy),
        .stream_fault(stream_fault),
        .stream_header_valid(stream_header_valid),
        .stream_header(stream_header),
        .service_failed(service_failed)
    );
    taau_read_stream_integration #(.MEMORY_BYTES(MEMORY_BYTES),
        .TIMEOUT_CYCLES(BIST_TIMEOUT_CYCLES)) u_read_stream(
        .s_clk(sys_clk_p),.p_clk(p_clk),.reset_async(word_reset_async),
        .s_cancel(p_reset||!source_online||!source_calibrated||source_fault||island_failed||word_epoch_failed),
        .memory_fault(source_fault||island_failed||word_epoch_failed),
        .stream_arm_valid(stream_arm_valid),
        .stream_arm_ready(stream_arm_ready),
        .stream_arm_addr(stream_arm_addr),
        .stream_arm_bytes(stream_arm_bytes),
        .stream_done_valid(stream_done_valid),
        .stream_done_ready(stream_done_ready),
        .stream_done_error(stream_done_error),
        .stream_done_bytes(stream_done_bytes),
        .stream_busy(stream_busy),
        .stream_fault(stream_fault),
        .stream_header_valid(stream_header_valid),
        .stream_header(stream_header),
        .p_host_valid(c2h_valid),.p_host_addr(c2h_addr),.p_host_length_dw(c2h_length_dw),.p_host_tag(c2h_tag),
        .p_run(native_run),.p_link(native_link),.p_c2h_enable(native_c2h_enable),
        .p_queue_full(native_queue_full),.p_queue_empty(native_queue_empty),.p_idle(native_idle),
        .p_native_valid(stream_native_valid),.p_native_addr(stream_native_addr),
        .p_native_length_dw(stream_native_length_dw),.p_native_tag(stream_native_tag),
        .p_mailbox_valid(mailbox_c2h_valid),.p_mailbox_req_en(mailbox_ram_req_en),
        .p_ram_req_en(ram_req_en),.p_ram_req_addr(ram_req_addr),.p_ram_req_len(ram_req_len),
        .p_mailbox_data(mailbox_ram_reply_data),.p_ram_reply_data(ram_reply_data),.p_busy(),.p_fault(),
        .service_desc_valid(service_desc_valid),
        .service_desc_ready(service_desc_ready),
        .service_desc_write(service_desc_write),
        .service_desc_addr(service_desc_addr),
        .service_desc_bytes(service_desc_bytes),
        .service_desc_tag(service_desc_tag),
        .service_s_valid(service_s_valid),
        .service_s_ready(service_s_ready),
        .service_s_data(service_s_data),
        .service_s_keep(service_s_keep),
        .service_s_last(service_s_last),
        .service_m_valid(service_m_valid),
        .service_m_ready(service_m_ready),
        .service_m_data(service_m_data),
        .service_m_keep(service_m_keep),
        .service_m_last(service_m_last),
        .service_status_valid(service_status_valid),
        .service_status_ready(service_status_ready),
        .service_status_code(service_status_code),
        .service_status_tag(service_status_tag),
        .service_status_bytes(service_status_bytes),
        .burst_desc_valid(burst_desc_valid),
        .burst_desc_ready(burst_desc_ready),
        .burst_desc_write(burst_desc_write),
        .burst_desc_addr(burst_desc_addr),
        .burst_desc_bytes(burst_desc_bytes),
        .burst_desc_tag(burst_desc_tag),
        .burst_s_valid(burst_s_valid),
        .burst_s_ready(burst_s_ready),
        .burst_s_data(burst_s_data),
        .burst_s_keep(burst_s_keep),
        .burst_s_last(burst_s_last),
        .burst_m_valid(burst_m_valid),
        .burst_m_ready(burst_m_ready),
        .burst_m_data(burst_m_data),
        .burst_m_keep(burst_m_keep),
        .burst_m_last(burst_m_last),
        .burst_status_valid(burst_status_valid),
        .burst_status_ready(burst_status_ready),
        .burst_status_code(burst_status_code),
        .burst_status_tag(burst_status_tag),
        .burst_status_bytes(burst_status_bytes)
    );
    // Active-low calibration/fabric-ready/failure LEDs.
    assign ddr_status_led=~{island_failed||word_epoch_failed||service_failed||stream_fault,
        source_online&&source_calibrated&&!source_fault&&!word_epoch_failed,status_sync[2]};
endmodule
