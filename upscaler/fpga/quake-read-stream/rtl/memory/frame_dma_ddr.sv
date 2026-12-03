// Bounded, single-descriptor frame transport for Gowin x32 BL8 / 1:4 DDR3.
// All ports use clk (DDR IP clk_out). rst MUST also reset the DDR controller;
// after an ambiguous timeout/calibration failure, fault stays set until rst.
module frame_dma_ddr #(
    parameter logic [32:0] MEMORY_BYTES = 33'h040000000,
    parameter integer TIMEOUT_CYCLES = 1000000,
    parameter integer TAG_WIDTH = 16,
    // Exact verdict must accompany this very descriptor, never a live bus hint.
    parameter integer PREVALIDATED_DESCRIPTOR_RANGE = 0,
    // Reserve return storage from APP command acceptance until stream retirement.
    parameter integer READ_FIFO_DEPTH = 2
)(
    input wire clk, input wire rst, input wire init_calib_complete,
    input wire desc_valid, output wire desc_ready,
    input wire desc_write, input wire [31:0] desc_addr,
    input wire [31:0] desc_bytes, input wire [TAG_WIDTH-1:0] desc_tag,
    input wire desc_range_error,
    input wire s_valid, output wire s_ready,
    input wire [255:0] s_data, input wire [31:0] s_keep, input wire s_last,
    output wire m_valid, input wire m_ready,
    output wire [255:0] m_data, output wire [31:0] m_keep, output wire m_last,
    output reg status_valid, input wire status_ready,
    output reg [3:0] status_code, output wire [TAG_WIDTH-1:0] status_tag,
    output wire [31:0] status_bytes, output reg fault, output wire busy,
    output wire [28:0] app_addr, output wire [2:0] app_cmd,
    output wire app_en, input wire app_rdy, output wire app_burst,
    output wire [255:0] app_wdf_data, output wire [31:0] app_wdf_mask,
    output wire app_wdf_wren, output wire app_wdf_end, input wire app_wdf_rdy,
    input wire [255:0] app_rd_data, input wire app_rd_data_valid,
    input wire app_rd_data_end
);
    localparam [3:0] OK=0, ALIGN=1, RANGE=2, EMPTY=3, STREAM=4,
                     TIMEOUT=5, CALIB=6, RESPONSE=7;
    localparam [2:0] IDLE=0, CAL_WAIT=1, WRITE_DATA=2, WRITE_ISSUE=3,
                     READ_ISSUE=4, READ_PREP=5;
    reg [2:0] state;
    reg write_op, cmd_done, data_done, calibrated_once;
    reg [31:0] remaining;
    // Keep the qualified descriptor/retirement cone off the 32 address CEs.
    // Only the inactive copy samples a candidate; the old FSM publication edge
    // selects that very sample. The zero overlay preserves reset-visible
    // app_addr without resetting either private copy.
    (* syn_preserve=1 *) reg [31:0] address_copy0,address_copy1;
    (* syn_preserve=1 *) reg address_selected,address_zero;
    wire [31:0] address=address_zero ? 32'b0 : address_selected ? address_copy1 : address_copy0;
    // Each address load/advance is followed by WRITE_DATA or READ_PREP before
    // another APP command may advance it. Compute the full carry in that interval,
    // rather than placing address+32 on the acceptance-controlled address D path.
    // This private candidate needs no reset/ownership enable: the FSM cannot use
    // it until at least one clock after publishing its current address.
    (* syn_preserve=1 *) reg [31:0] next_address;
    always @(posedge clk) next_address <= address + 32'd32;
    wire [31:0] private_address_candidate=state==IDLE ? desc_addr : next_address;
    // Inactive copies may sample privately without the global fault/admission
    // cone. The original FSM alone publishes a copy on its old capture edge.
    // Small zero overlays preserve even invalid public payloads after reset.
    (* syn_preserve=1 *) reg [255:0] data_copy0,data_copy1;
    (* syn_preserve=1 *) reg data_selected,data_zero;
    wire [255:0] data_buffer=data_zero ? 256'b0 : data_selected ? data_copy1 : data_copy0;
    wire [255:0] private_data_candidate=state==WRITE_DATA ? s_data : app_rd_data;
    (* syn_preserve=1 *) reg [TAG_WIDTH-1:0] tag_copy0,tag_copy1;
    (* syn_preserve=1 *) reg tag_selected,tag_zero;
    assign status_tag=tag_zero ? {TAG_WIDTH{1'b0}} : tag_selected ? tag_copy1 : tag_copy0;
    (* syn_preserve=1 *) reg [31:0] bytes_copy0,bytes_copy1;
    (* syn_preserve=1 *) reg bytes_selected,bytes_zero;
    assign status_bytes=bytes_zero ? 32'b0 : bytes_selected ? bytes_copy1 : bytes_copy0;
    reg [31:0] keep_buffer;
    reg [31:0] watchdog;
    localparam integer READ_POINTER_BITS = READ_FIFO_DEPTH > 1 ? $clog2(READ_FIFO_DEPTH) : 1;
    localparam integer READ_COUNT_BITS = $clog2(READ_FIFO_DEPTH + 1);
    reg [255:0] read_fifo [0:READ_FIFO_DEPTH-1];
    reg [READ_POINTER_BITS-1:0] read_write_pointer, read_pointer;
    reg [READ_COUNT_BITS-1:0] read_reserved, read_inflight, read_queued;
    reg [31:0] read_issue_remaining;
    wire enabled = !rst && !fault && init_calib_complete;
    wire [5:0] beat_bytes = remaining >= 32 ? 6'd32 : remaining[5:0];
    wire [31:0] private_bytes_candidate=status_bytes+beat_bytes;
    wire [31:0] beat_keep = 32'hffffffff >> (32 - beat_bytes);
    wire final_beat = remaining <= 32;
    wire cmd_fire = app_en && app_rdy;
    wire data_fire = app_wdf_wren && app_wdf_rdy;
    wire read_active = state == READ_PREP || state == READ_ISSUE;
    wire read_pop = m_valid && m_ready;
    wire read_credit = read_reserved < READ_FIFO_DEPTH || read_pop;
    wire read_command_fire = read_active && cmd_fire;
    wire response_expected = read_inflight != 0 || read_command_fire;
    wire read_response = app_rd_data_valid && response_expected;
    wire read_room = read_queued < READ_FIFO_DEPTH || read_pop;
    wire read_push = read_response && read_room;
    wire response_error = app_rd_data_valid &&
                          (!response_expected || !app_rd_data_end || !read_room);
    wire progress = (state == CAL_WAIT && init_calib_complete) || state == READ_PREP ||
                    (s_valid && s_ready) || (m_valid && m_ready) ||
                    cmd_fire || data_fire || (app_rd_data_valid && response_expected);
    wire [32:0] end_address = {1'b0, desc_addr} + {1'b0, desc_bytes};
    wire [32:0] burst_end_address = (end_address + 33'd31) & 33'h1ffffffe0;
    wire live_descriptor_range_error = burst_end_address > MEMORY_BYTES || end_address > 33'h080000000;
    wire selected_descriptor_range_error = PREVALIDATED_DESCRIPTOR_RANGE ? desc_range_error : live_descriptor_range_error;

    // APP responses cannot be stalled. A reservation includes both commands
    // awaiting their response and returned beats awaiting the stream consumer.
    // Faults retain this storage and capture accepted late returns until the
    // same reset also resets the DDR controller. No new descriptor can reuse it.
    always @(posedge clk) begin
        if (rst || (desc_valid && desc_ready)) begin
            read_write_pointer <= 0;
            read_pointer <= 0;
            read_reserved <= 0;
            read_inflight <= 0;
            read_queued <= 0;
        end else begin
            if (read_push) begin
                read_fifo[read_write_pointer] <= app_rd_data;
                if (READ_FIFO_DEPTH > 1) read_write_pointer <= read_write_pointer + 1'b1;
            end
            if (read_pop && READ_FIFO_DEPTH > 1) read_pointer <= read_pointer + 1'b1;
            case ({read_command_fire, read_pop})
                2'b10: read_reserved <= read_reserved + 1'b1;
                2'b01: read_reserved <= read_reserved - 1'b1;
                default: begin end
            endcase
            case ({read_command_fire, read_response})
                2'b10: read_inflight <= read_inflight + 1'b1;
                2'b01: read_inflight <= read_inflight - 1'b1;
                default: begin end
            endcase
            case ({read_push, read_pop})
                2'b10: read_queued <= read_queued + 1'b1;
                2'b01: read_queued <= read_queued - 1'b1;
                default: begin end
            endcase
        end
    end

    always @(posedge clk) begin
        if(address_selected)address_copy0<=private_address_candidate;
        else address_copy1<=private_address_candidate;
        if(data_selected)data_copy0<=private_data_candidate;
        else data_copy1<=private_data_candidate;
        if(tag_selected)tag_copy0<=desc_tag;
        else tag_copy1<=desc_tag;
        if(bytes_selected)bytes_copy0<=private_bytes_candidate;
        else bytes_copy1<=private_bytes_candidate;
    end

    assign busy = state != IDLE || status_valid || fault;
    assign desc_ready = !rst && !fault && state == IDLE && !status_valid;
    assign s_ready = enabled && state == WRITE_DATA;
    assign m_valid = enabled && read_active && read_queued != 0;
    assign m_data = read_active && read_queued != 0 ? read_fifo[read_pointer] : data_buffer;
    assign m_keep = beat_keep;
    assign m_last = final_beat;
    // x32 data: addresses count four-byte DDR words, BL8 advances eight.
    assign app_addr = address[30:2];
    assign app_cmd = write_op ? 3'b000 : 3'b001;
    assign app_en = enabled && ((state == WRITE_ISSUE && !cmd_done) ||
                    (state == READ_ISSUE && read_issue_remaining != 0 && read_credit));
    // The configured IP is fixed BL8; burst is used only by OTF mode.
    assign app_burst = 1'b0;
    assign app_wdf_data = data_buffer;
    assign app_wdf_mask = ~keep_buffer;
    assign app_wdf_wren = enabled && state == WRITE_ISSUE && !data_done;
    assign app_wdf_end = app_wdf_wren;

    task automatic finish(input [3:0] code, input fatal_error);
        begin
            state <= IDLE;
            status_valid <= 1;
            status_code <= code;
            if (fatal_error) fault <= 1;
        end
    endtask

    always @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            status_valid <= 0; status_code <= OK; tag_zero <= 1;
            tag_selected <= 0; bytes_selected <= 0;
            bytes_zero <= 1; fault <= 0; write_op <= 0; calibrated_once <= 0;
            cmd_done <= 0; data_done <= 0; address_selected <= 0; address_zero <= 1; remaining <= 0;
            data_selected <= 0; data_zero <= 1; keep_buffer <= 0; watchdog <= 0;
            read_issue_remaining <= 0;
        end else begin
            if (init_calib_complete) calibrated_once <= 1;
            if (status_valid && status_ready) status_valid <= 0;
            if (state == IDLE || progress) watchdog <= 0;
            else if (!fault) watchdog <= watchdog + 1'b1;

            if (read_push && app_rd_data_end && enabled) begin
                data_selected <= !data_selected;
                data_zero <= 0;
            end
            // Count exactly what the consumer accepted, including a valid
            // prefix retired on the same edge that latches a later APP fault.
            if (read_pop) begin
                bytes_selected <= !bytes_selected;
                bytes_zero <= 0;
                if (!final_beat) remaining <= remaining - 32;
            end

            if (!fault) begin
                // Never reuse a read response after abort. A shared reset is
                // required because the app read interface has no cancel/tag.
                if (calibrated_once && !init_calib_complete) begin
                    fault <= 1;
                    if (!status_valid || status_ready) begin
                        if (state == IDLE) begin tag_zero <= 1; bytes_zero <= 1; end
                        finish(CALIB, 1);
                    end
                end
                else if (response_error) begin
                    // Preserve any held completion until its consumer accepts it.
                    fault <= 1;
                    if (!status_valid || status_ready) begin
                        if (state == IDLE) begin tag_zero <= 1; bytes_zero <= 1; end
                        finish(RESPONSE, 1);
                    end
                end else if (state == WRITE_ISSUE && (!cmd_done || !data_done) &&
                             (cmd_done || app_rdy) && (data_done || app_wdf_rdy)) begin
                    // A reachable issue state is enabled and cannot retain two
                    // done flags: their completing edge always leaves it. This
                    // retirement includes a new acceptance, so progress is true
                    // and timeout cannot win. Keep its selector CEs off the
                    // global progress/watchdog qualification below.
                    if (cmd_fire) cmd_done <= 1;
                    if (data_fire) data_done <= 1;
                    bytes_selected <= !bytes_selected; bytes_zero <= 0;
                    if (final_beat) finish(OK, 0);
                    else begin
                        address_selected <= !address_selected; address_zero <= 0; remaining <= remaining - 32;
                        state <= WRITE_DATA;
                    end
                end else if (state == WRITE_DATA && s_valid) begin
                    // Fatal priorities above imply enabled in this reachable
                    // state. Acceptance itself is progress, even for a malformed
                    // beat, so its original STREAM/capture edge precedes timeout.
                    // Sparse keeps are allowed within the descriptor span.
                    // Tail bytes outside that span must remain masked.
                    if (s_last != final_beat || (s_keep & ~beat_keep) != 0)
                        finish(STREAM, 1);
                    else begin
                        data_selected <= !data_selected; data_zero <= 0; keep_buffer <= s_keep;
                        cmd_done <= 0; data_done <= 0; state <= WRITE_ISSUE;
                    end
                end else if (read_pop && final_beat)
                    finish(OK, 0);
                else if (state != IDLE && !progress && watchdog >= TIMEOUT_CYCLES-1)
                    finish(TIMEOUT, 1);
                else case (state)
                    // IDLE, !rst and !fault are already established here; keep
                    // local admission off the exported READY round trip.
                    IDLE: if (desc_valid && !status_valid) begin
                        tag_selected <= !tag_selected; tag_zero <= 0; bytes_zero <= 1; status_code <= OK;
                        write_op <= desc_write; address_selected <= !address_selected; address_zero <= 0; remaining <= desc_bytes;
                        read_issue_remaining <= desc_bytes;
                        cmd_done <= 0; data_done <= 0;
                        if (desc_addr[4:0] != 0) finish(ALIGN, 0);
                        else if (desc_bytes == 0) finish(EMPTY, 0);
                        else if (selected_descriptor_range_error)
                            finish(RANGE, 0);
                        else if (!init_calib_complete) state <= CAL_WAIT;
                        else state <= desc_write ? WRITE_DATA : READ_PREP;
                    end
                    CAL_WAIT: if (init_calib_complete)
                        state <= write_op ? WRITE_DATA : READ_PREP;
                    WRITE_DATA: begin
                        // Accepted beats are handled above; a source stall holds.
                    end
                    WRITE_ISSUE: begin
                        if (cmd_fire) cmd_done <= 1;
                        if (data_fire) data_done <= 1;
                    end
                    READ_PREP: state <= READ_ISSUE;
                    READ_ISSUE: if (read_command_fire) begin
                        if (read_issue_remaining <= 32) read_issue_remaining <= 0;
                        else begin
                            read_issue_remaining <= read_issue_remaining - 32;
                            address_selected <= !address_selected;
                            address_zero <= 0;
                        end
                        state <= READ_PREP;
                    end
                    default: finish(RESPONSE, 1);
                endcase
            end
        end
    end
`ifndef SYNTHESIS
    initial begin
        if (READ_FIFO_DEPTH < 1 || READ_FIFO_DEPTH > 8 ||
            (READ_FIFO_DEPTH & (READ_FIFO_DEPTH - 1)) != 0)
            $fatal(1, "READ_FIFO_DEPTH must be a power of two from 1 to 8");
    end
`endif
endmodule
