`timescale 1ns / 1ps

module mygpu_tile_page_prefetch #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer PAGE_BEATS = 4,
    parameter integer PAGE_WORD_WIDTH = DATA_WIDTH * PAGE_BEATS
) (
    input wire clk,
    input wire resetn,

    input wire start,
    input wire enable,
    input wire [ADDR_WIDTH-1:0] list_base_addr,
    input wire [31:0] first_page_index,
    input wire advance_page,
    input wire current_access,

    output reg current_valid,
    output reg [PAGE_WORD_WIDTH-1:0] current_data,
    output reg [31:0] current_page_index,
    output reg [31:0] current_next_page,
    output reg [3:0] current_entry_count,

    output reg list_read_req,
    output reg [ADDR_WIDTH-1:0] list_read_addr,
    output wire [7:0] list_read_len,
    input wire list_read_grant,
    input wire [DATA_WIDTH-1:0] list_read_rdata,
    input wire [1:0] list_read_rresp,
    input wire list_read_rvalid,
    output wire list_read_rready,

    output reg current_hit_event,
    output reg next_hit_event,
    output reg request_event,
    output reg completion_event,
    output reg wait_event,
    output reg error,
    output reg [1:0] error_resp
);

    localparam integer PAGE_MAX_ENTRIES = 14;
    localparam integer PAGE_ENTRY_BITS = PAGE_MAX_ENTRIES * 32;
    localparam integer PAGE_FINAL_BEAT_BASE =
        DATA_WIDTH * (PAGE_BEATS - 1);
    localparam integer PAGE_FINAL_COUNT_LSB =
        PAGE_ENTRY_BITS + 32 - PAGE_FINAL_BEAT_BASE;
    localparam integer PAGE_FINAL_NEXT_LSB =
        PAGE_ENTRY_BITS - PAGE_FINAL_BEAT_BASE;
    localparam integer PAGE_ADDR_SHIFT = 6;
    localparam [31:0] PAGE_NULL = 32'hffff_ffff;
    localparam [1:0] AXI_RESP_OKAY = 2'b00;
    localparam [7:0] PAGE_LAST_BEAT = PAGE_BEATS - 1;

    reg enabled;
    reg demand_page_present;
    reg prefetch_valid;
    reg [PAGE_WORD_WIDTH-1:0] prefetch_data;
    reg [31:0] prefetch_page_index;
    reg [31:0] prefetch_next_page;
    reg [3:0] prefetch_entry_count;
    reg next_page_match_q;
    reg prefetch_valid_q;
    reg promote_active;
    reg [1:0] promote_beat;

    reg fetch_active;
    reg fetch_into_prefetch;
    reg fetch_error_seen;
    reg [7:0] fetch_beat;
    reg [31:0] fetch_page_index;
    reg response_valid_q;
    reg [DATA_WIDTH-1:0] response_data_q;
    reg [1:0] response_resp_q;
    reg fetch_addr_issue;
    reg fetch_addr_busy;
    reg [ADDR_WIDTH-1:0] fetch_addr_base;
    reg [ADDR_WIDTH-1:0] fetch_addr_offset;

    wire fetch_addr_valid;
    wire signed [63:0] fetch_addr_value;
    mygpu_s64_add_pipeline fetch_page_addr_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(fetch_addr_issue),
        .in_a(fetch_addr_base),
        .in_b(fetch_addr_offset),
        .out_valid(fetch_addr_valid),
        .out_value(fetch_addr_value)
    );

    wire fetch_last =
        response_valid_q && fetch_beat == PAGE_LAST_BEAT;
    wire fetch_response_error =
        response_resp_q != AXI_RESP_OKAY;
    wire fetch_final_count_zero =
        fetch_last &&
        response_data_q[PAGE_FINAL_COUNT_LSB +: 4] == 4'd0;
    wire matching_prefetch =
        prefetch_valid &&
        prefetch_page_index == current_page_index;

    assign list_read_len = PAGE_BEATS - 1;
    assign list_read_rready = fetch_active;

    task launch_fetch;
        input target_prefetch;
        input [31:0] page_index;
        begin
            fetch_into_prefetch <= target_prefetch;
            fetch_page_index <= page_index;
            fetch_addr_base <= list_base_addr;
            fetch_addr_offset <=
                {{(ADDR_WIDTH-38){1'b0}}, page_index, 6'd0};
            fetch_addr_issue <= 1'b1;
            fetch_addr_busy <= 1'b1;
        end
    endtask

    // Page contents are payload guarded by current_valid/prefetch_valid. Keep
    // them off reset and make the registered promotion state the only control
    // feeding the wide current-page write enables.
    always @(posedge clk) begin
        if (response_valid_q && fetch_active) begin
            if (fetch_into_prefetch) begin
                case (fetch_beat)
                    8'd0: prefetch_data[127:0] <= response_data_q;
                    8'd1: prefetch_data[255:128] <= response_data_q;
                    8'd2: prefetch_data[383:256] <= response_data_q;
                    default: prefetch_data[511:384] <= response_data_q;
                endcase
            end else begin
                case (fetch_beat)
                    8'd0: current_data[127:0] <= response_data_q;
                    8'd1: current_data[255:128] <= response_data_q;
                    8'd2: current_data[383:256] <= response_data_q;
                    default: current_data[511:384] <= response_data_q;
                endcase
            end
        end

        if (promote_active) begin
            case (promote_beat)
                2'd0: current_data[127:0] <= prefetch_data[127:0];
                2'd1: current_data[255:128] <= prefetch_data[255:128];
                2'd2: current_data[383:256] <= prefetch_data[383:256];
                default: current_data[511:384] <=
                    prefetch_data[511:384];
            endcase
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            enabled <= 1'b0;
            demand_page_present <= 1'b0;
            current_valid <= 1'b0;
            current_page_index <= PAGE_NULL;
            current_next_page <= PAGE_NULL;
            current_entry_count <= 4'd0;
            prefetch_valid <= 1'b0;
            prefetch_page_index <= PAGE_NULL;
            prefetch_next_page <= PAGE_NULL;
            prefetch_entry_count <= 4'd0;
            next_page_match_q <= 1'b0;
            prefetch_valid_q <= 1'b0;
            promote_active <= 1'b0;
            promote_beat <= 2'd0;
            fetch_active <= 1'b0;
            fetch_into_prefetch <= 1'b0;
            fetch_error_seen <= 1'b0;
            fetch_beat <= 8'd0;
            fetch_page_index <= PAGE_NULL;
            response_valid_q <= 1'b0;
            response_data_q <= {DATA_WIDTH{1'b0}};
            response_resp_q <= AXI_RESP_OKAY;
            fetch_addr_issue <= 1'b0;
            fetch_addr_busy <= 1'b0;
            fetch_addr_base <= {ADDR_WIDTH{1'b0}};
            fetch_addr_offset <= {ADDR_WIDTH{1'b0}};
            list_read_req <= 1'b0;
            list_read_addr <= {ADDR_WIDTH{1'b0}};
            current_hit_event <= 1'b0;
            next_hit_event <= 1'b0;
            request_event <= 1'b0;
            completion_event <= 1'b0;
            wait_event <= 1'b0;
            error <= 1'b0;
            error_resp <= AXI_RESP_OKAY;
        end else if (start) begin
            enabled <= enable;
            demand_page_present <= enable && first_page_index != PAGE_NULL;
            current_valid <= 1'b0;
            current_page_index <= enable ? first_page_index : PAGE_NULL;
            current_next_page <= PAGE_NULL;
            current_entry_count <= 4'd0;
            prefetch_valid <= 1'b0;
            prefetch_page_index <= PAGE_NULL;
            prefetch_next_page <= PAGE_NULL;
            prefetch_entry_count <= 4'd0;
            next_page_match_q <= 1'b0;
            prefetch_valid_q <= 1'b0;
            promote_active <= 1'b0;
            promote_beat <= 2'd0;
            fetch_active <= 1'b0;
            fetch_into_prefetch <= 1'b0;
            fetch_error_seen <= 1'b0;
            fetch_beat <= 8'd0;
            fetch_page_index <= PAGE_NULL;
            response_valid_q <= 1'b0;
            response_data_q <= {DATA_WIDTH{1'b0}};
            response_resp_q <= AXI_RESP_OKAY;
            fetch_addr_issue <= 1'b0;
            fetch_addr_busy <= 1'b0;
            fetch_addr_base <= {ADDR_WIDTH{1'b0}};
            fetch_addr_offset <= {ADDR_WIDTH{1'b0}};
            list_read_req <= 1'b0;
            list_read_addr <= {ADDR_WIDTH{1'b0}};
            current_hit_event <= 1'b0;
            next_hit_event <= 1'b0;
            request_event <= 1'b0;
            completion_event <= 1'b0;
            wait_event <= 1'b0;
            error <= 1'b0;
            error_resp <= AXI_RESP_OKAY;
        end else begin
            fetch_addr_issue <= 1'b0;
            // Before advance, compare with the successor; after advance,
            // current_page_index already names the page being awaited. The
            // latter also permits a prefetch that completes after advance.
            // Keep the result registered off the wide promotion enables.
            next_page_match_q <= current_valid ?
                (prefetch_valid && prefetch_page_index == current_next_page) :
                matching_prefetch;
            prefetch_valid_q <= prefetch_valid;
            current_hit_event <= current_access && current_valid;
            next_hit_event <= 1'b0;
            request_event <= 1'b0;
            completion_event <= 1'b0;
            wait_event <= enabled && demand_page_present && !current_valid;

            response_valid_q <= list_read_rvalid && fetch_active;
            if (list_read_rvalid && fetch_active) begin
                response_data_q <= list_read_rdata;
                response_resp_q <= list_read_rresp;
            end

            if (list_read_req && list_read_grant) begin
                list_read_req <= 1'b0;
                fetch_active <= 1'b1;
                fetch_error_seen <= 1'b0;
                fetch_beat <= 8'd0;
                request_event <= 1'b1;
            end

            if (fetch_addr_valid && fetch_addr_busy) begin
                list_read_addr <= fetch_addr_value;
                list_read_req <= 1'b1;
                fetch_addr_busy <= 1'b0;
            end

            if (response_valid_q && fetch_active) begin
                if (fetch_response_error) begin
                    fetch_error_seen <= 1'b1;
                    error_resp <= list_read_rresp;
                end

                if (fetch_last) begin
                    fetch_active <= 1'b0;
                    fetch_beat <= 8'd0;
                    completion_event <= 1'b1;
                    if (fetch_error_seen || fetch_response_error ||
                        fetch_final_count_zero) begin
                        error <= 1'b1;
                        if (!fetch_error_seen && !fetch_response_error) begin
                            error_resp <= AXI_RESP_OKAY;
                        end
                        if (fetch_into_prefetch) begin
                            prefetch_valid <= 1'b0;
                        end else begin
                            current_valid <= 1'b0;
                        end
                    end else if (fetch_into_prefetch) begin
                        prefetch_page_index <= fetch_page_index;
                        prefetch_entry_count <= response_data_q[
                            PAGE_FINAL_COUNT_LSB +: 4];
                        prefetch_next_page <= response_data_q[
                            PAGE_FINAL_NEXT_LSB +: 32];
                        prefetch_valid <= 1'b1;
                    end else begin
                        current_page_index <= fetch_page_index;
                        current_entry_count <= response_data_q[
                            PAGE_FINAL_COUNT_LSB +: 4];
                        current_next_page <= response_data_q[
                            PAGE_FINAL_NEXT_LSB +: 32];
                        current_valid <= 1'b1;
                    end
                end else begin
                    fetch_beat <= fetch_beat + 8'd1;
                end
            end

            if (advance_page) begin
                current_valid <= 1'b0;
                demand_page_present <= current_next_page != PAGE_NULL;
                current_page_index <= current_next_page;
                current_next_page <= PAGE_NULL;
                current_entry_count <= 4'd0;
                promote_active <= 1'b0;
                promote_beat <= 2'd0;
            end else if (!current_valid && next_page_match_q &&
                         !promote_active && prefetch_valid && !error) begin
                promote_active <= 1'b1;
                promote_beat <= 2'd0;
            end else if (promote_active) begin
                if (promote_beat == 2'd3) begin
                    current_valid <= 1'b1;
                    current_page_index <= prefetch_page_index;
                    current_next_page <= prefetch_next_page;
                    current_entry_count <= prefetch_entry_count;
                    prefetch_valid <= 1'b0;
                    prefetch_page_index <= PAGE_NULL;
                    prefetch_next_page <= PAGE_NULL;
                    prefetch_entry_count <= 4'd0;
                    promote_active <= 1'b0;
                    promote_beat <= 2'd0;
                    next_hit_event <= 1'b1;
                end else begin
                    promote_beat <= promote_beat + 2'd1;
                end
            end

            if (enabled && !error && !list_read_req && !fetch_active &&
                !fetch_addr_busy) begin
                // On prefetch completion, allow one edge for next_page_match_q
                // to sample the published tag before launching a demand miss.
                // A matching late response must promote without a second read.
                if (!current_valid && demand_page_present &&
                    (!prefetch_valid || (prefetch_valid_q && !next_page_match_q))) begin
                    launch_fetch(1'b0, current_page_index);
                end else if (current_valid &&
                             current_next_page != PAGE_NULL &&
                             !prefetch_valid) begin
                    launch_fetch(1'b1, current_next_page);
                end
            end
        end
    end

endmodule
