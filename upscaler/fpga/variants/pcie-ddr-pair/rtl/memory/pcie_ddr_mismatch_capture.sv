// Passive first DDR data-mismatch evidence. No signal here controls the BIST,
// memory interface, reset policy or PCIe path. The held mailbox protocol is a
// source-level CDC mechanism, not a claim of physical CDC/timing qualification.
module pcie_ddr_mismatch_capture (
    input wire ref_clk, rst_n, app_clk, app_reset,
    input wire compare_failed, test_fail,
    input wire [3:0] test_phase,
    input wire calibrated, dma_fault,
    input wire [255:0] observed_data, expected_data,
    input wire [31:0] byte_address, write_beats, read_beats, read_keep,
    input wire [15:0] desc_tag,
    input wire read_valid, read_ready, read_last, status_valid, status_ready,
    output wire [511:0] mismatch_payload,
    output wire [511:0] mismatch_detail
);
    wire [255:0] data_xor = observed_data ^ expected_data;
    wire [31:0] bad_byte_mask;
    wire [7:0] bad_lane_mask;
    genvar byte_index, lane_index, word_index;
    generate
        for (byte_index=0; byte_index<32; byte_index=byte_index+1) begin: byte_mask
            // A byte/lane with only unknown differences remains unknown.
            // Do not turn X/Z samples into invented clean or known bad data.
            assign bad_byte_mask[byte_index] = |data_xor[8*byte_index+:8];
        end
        for (lane_index=0; lane_index<8; lane_index=lane_index+1) begin: lane_mask
            assign bad_lane_mask[lane_index] = |bad_byte_mask[4*lane_index+:4];
        end
    endgenerate

    wire [511:0] capture_detail;
    assign capture_detail[0*32+:32] = 32'h44444d31;
    // Valid/closed are receiver-domain publication flags, filled below.
    assign capture_detail[1*32+:32] = {
        8'd1, status_ready, status_valid, read_ready, read_valid,
        app_reset, dma_fault, calibrated, read_last, test_phase, 4'd5, 8'd0
    };
    assign capture_detail[2*32+:32] = byte_address;
    assign capture_detail[3*32+:32] = {8'd0, bad_lane_mask, desc_tag};
    assign capture_detail[4*32+:32] = write_beats;
    // The comparison event is on this read handshake; read_beats is pre-edge.
    assign capture_detail[5*32+:32] = read_beats + 32'd1;
    assign capture_detail[6*32+:32] = bad_byte_mask;
    assign capture_detail[7*32+:32] = read_keep;
    assign capture_detail[8*32+:256] = data_xor;

    reg terminal_closed = 1'b0;
    reg mismatch_captured = 1'b0;
    reg [1023:0] source_bundle = 1024'd0;
    always @(posedge app_clk or negedge rst_n) begin
        if (!rst_n) begin
            terminal_closed <= 1'b0;
            mismatch_captured <= 1'b0;
            source_bundle <= 1024'd0;
        end else if (!terminal_closed && !app_reset) begin
            // An earlier non-data terminal failure closes this epoch without
            // inventing a mismatch. An earlier PASS deliberately does not.
            if (test_fail) begin
                terminal_closed <= 1'b1;
            end else if (compare_failed) begin
                terminal_closed <= 1'b1;
                mismatch_captured <= 1'b1;
                source_bundle <= {capture_detail, expected_data, observed_data};
            end
        end
    end

    // The complete 1024-bit source bundle stays immutable until board reset.
    // Synchronize its persistent token, then allow an explicit settle edge
    // before the following edge copies the entire stable bundle atomically.
    // A stopped APP clock or local app_reset cannot erase a captured record.
    (* ASYNC_REG="TRUE" *) reg captured_meta = 1'b0;
    (* ASYNC_REG="TRUE" *) reg captured_sync = 1'b0;
    (* ASYNC_REG="TRUE" *) reg closed_meta = 1'b0;
    (* ASYNC_REG="TRUE" *) reg closed_sync = 1'b0;
    reg settle_pending = 1'b0;
    reg valid_ref = 1'b0;
    reg [1023:0] received_bundle = 1024'd0;
    always @(posedge ref_clk or negedge rst_n) begin
        if (!rst_n) begin
            captured_meta <= 1'b0;
            captured_sync <= 1'b0;
            closed_meta <= 1'b0;
            closed_sync <= 1'b0;
            settle_pending <= 1'b0;
            valid_ref <= 1'b0;
            received_bundle <= 1024'd0;
        end else begin
            captured_meta <= mismatch_captured;
            captured_sync <= captured_meta;
            closed_meta <= terminal_closed;
            closed_sync <= closed_meta;
            if (!valid_ref && captured_sync) begin
                if (settle_pending) begin
                    received_bundle <= source_bundle;
                    valid_ref <= 1'b1;
                end else begin
                    settle_pending <= 1'b1;
                end
            end
        end
    end

    assign mismatch_payload = valid_ref ? received_bundle[511:0] : 512'd0;
    assign mismatch_detail[0*32+:32] = 32'h44444d31;
    assign mismatch_detail[1*32+:32] = {
        8'd1, valid_ref ? received_bundle[512+1*32+8+:16] : 16'd0,
        6'd0, closed_sync, valid_ref
    };
    generate
        for (word_index=2; word_index<16; word_index=word_index+1) begin: detail_word
            assign mismatch_detail[word_index*32+:32] = valid_ref ?
                received_bundle[512+word_index*32+:32] : 32'd0;
        end
    endgenerate
endmodule
