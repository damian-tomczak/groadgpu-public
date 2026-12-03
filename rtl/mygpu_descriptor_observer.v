`timescale 1ns / 1ps

// Passive DTR1 observations appended to the unused 96 bytes of a setup slot.
// No observer output controls the cache, frontend or AXI handshakes.
module mygpu_descriptor_observer (
    input wire clk,
    input wire resetn,
    input wire enable,
    input wire begin_primitive,
    input wire [31:0] triangle_index,
    input wire textured,
    input wire lookup_event,
    input wire [11:0] lookup_index,
    input wire [11:0] lookup_tag,
    input wire lookup_valid,
    input wire lookup_hit,
    input wire [127:0] lookup_data,
    input wire ar_event,
    input wire [63:0] araddr,
    input wire [7:0] arid,
    input wire [7:0] arlen,
    input wire [2:0] arsize,
    input wire raw_r_event,
    input wire [127:0] raw_rdata,
    input wire [7:0] raw_rid,
    input wire [1:0] raw_rresp,
    input wire raw_rlast,
    input wire response_event,
    input wire [127:0] response_data,
    input wire [7:0] response_id,
    input wire [1:0] response_resp,
    input wire response_last,
    input wire commit_event,
    input wire commit_refill,
    input wire [11:0] commit_index,
    input wire [127:0] commit_data,
    input wire setup_event,
    output wire [767:0] record
);
    reg [11:0] flags;
    reg [31:0] triangle_q;
    reg [11:0] index_q, tag_q, commit_index_q;
    reg [63:0] araddr_q;
    reg [7:0] arid_q, arlen_q, raw_rid_q, response_id_q;
    reg [2:0] arsize_q;
    reg [1:0] raw_rresp_q, response_resp_q;
    reg raw_rlast_q, response_last_q;
    reg [127:0] lookup_data_q, raw_rdata_q, response_data_q, commit_data_q;

    // Only validity is reset. Payload is sampled at the existing stage events,
    // avoiding a wide reset/enable tree on the 400 MHz datapath.
    always @(posedge clk) begin
        if (!resetn || !enable)
            flags <= 12'd0;
        else if (begin_primitive)
            flags <= {3'd0, lookup_event, 4'd0,
                      lookup_event && lookup_hit,
                      lookup_event && lookup_valid, textured, 1'b1};
        else begin
            if (ar_event) flags[4] <= 1'b1;
            if (raw_r_event) flags[9] <= 1'b1;
            if (response_event) flags[5] <= 1'b1;
            if (commit_event) begin
                flags[6] <= 1'b1;
                flags[7] <= commit_refill;
            end
            if (setup_event) flags[10] <= 1'b1;
            if ((ar_event && flags[4]) || (raw_r_event && flags[9]) ||
                (response_event && flags[5]) || (commit_event && flags[6]) ||
                (setup_event && flags[10]))
                flags[11] <= 1'b1;
        end
    end

    always @(posedge clk) begin
        if (begin_primitive) begin
            triangle_q <= triangle_index;
            index_q <= lookup_index;
        end
        if (lookup_event) begin
            tag_q <= lookup_tag;
            lookup_data_q <= lookup_data;
        end
        if (ar_event) begin
            araddr_q <= araddr;
            arid_q <= arid;
            arlen_q <= arlen;
            arsize_q <= arsize;
        end
        if (raw_r_event) begin
            raw_rdata_q <= raw_rdata;
            raw_rid_q <= raw_rid;
            raw_rresp_q <= raw_rresp;
            raw_rlast_q <= raw_rlast;
        end
        if (response_event) begin
            response_data_q <= response_data;
            response_id_q <= response_id;
            response_resp_q <= response_resp;
            response_last_q <= response_last;
        end
        if (commit_event) begin
            commit_index_q <= commit_index;
            commit_data_q <= commit_data;
        end
    end

    wire [31:0] ar_info = {
        1'b0, flags[9] && raw_rlast_q,
        flags[9] ? raw_rresp_q : 2'd0,
        flags[9] ? raw_rid_q : 8'd0,
        1'b0, flags[4] ? arsize_q : 3'd0,
        flags[4] ? arlen_q : 8'd0,
        flags[4] ? arid_q : 8'd0
    };
    wire [31:0] response_info = {
        4'd0, flags[6] ? commit_index_q : 12'd0,
        5'd0, flags[5] && response_last_q,
        flags[5] ? response_resp_q : 2'd0,
        flags[5] ? response_id_q : 8'd0
    };
    assign record[127:0] = {20'd0, flags,
        4'd0, flags[2] ? tag_q : 12'd0, 4'd0, index_q,
        triangle_q, 32'h31525444}; // "DTR1", little-endian
    assign record[255:128] = {response_info, ar_info,
        flags[4] ? araddr_q : 64'd0};
    assign record[383:256] = flags[2] ? lookup_data_q : 128'd0;
    assign record[511:384] = flags[9] ? raw_rdata_q : 128'd0;
    assign record[639:512] = flags[5] ? response_data_q : 128'd0;
    assign record[767:640] = flags[6] ? commit_data_q : 128'd0;
endmodule
