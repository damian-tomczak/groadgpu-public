`timescale 1ns / 1ps

module mygpu_setup_cache_bank #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer SET_INDEX_WIDTH = 4
) (
    input wire clk,
    input wire resetn,
    input wire flush,
    input wire req_valid,
    input wire [31:0] req_triangle,
    input wire [1:0] req_lane,
    output wire req_grant,
    output wire [1:0] rsp_lane,
    output wire [DATA_WIDTH-1:0] rsp_data,
    output wire [1:0] rsp_resp,
    output wire rsp_last,
    output wire rsp_valid,
    output wire mem_read_req,
    output wire [ADDR_WIDTH-1:0] mem_read_addr,
    input wire mem_read_grant,
    input wire [DATA_WIDTH-1:0] mem_read_rdata,
    input wire [1:0] mem_read_rresp,
    input wire mem_read_rlast,
    input wire mem_read_rvalid,
    output wire mem_read_rready,
    output wire busy,
    output reg hit_event,
    output reg miss_event,
    output reg fill_event,
    output reg coalesced_event
);

    localparam integer CACHE_SETS = 1 << SET_INDEX_WIDTH;
    localparam integer CACHE_WAYS = 2;
    localparam integer RECORD_BEATS = 10;
    localparam integer RECORD_STRIDE_SHIFT = 8;
    localparam integer CACHE_WORDS =
        CACHE_SETS * CACHE_WAYS * RECORD_BEATS;
    localparam integer CACHE_ADDR_WIDTH = $clog2(CACHE_WORDS);
    localparam integer TAG_LSB = 2 + SET_INDEX_WIDTH;
    localparam integer TAG_WIDTH = 32 - TAG_LSB;
    localparam integer QUEUE_DEPTH = 4;
    localparam [1:0] AXI_RESP_OKAY = 2'b00;
    localparam [1:0] AXI_RESP_SLVERR = 2'b10;
    localparam [ADDR_WIDTH-1:0] SETUP_BASE_ADDR =
        {{(ADDR_WIDTH-32){1'b0}}, 32'h9100_0000};
    localparam [1:0] LOOKUP_IDLE = 2'd0;
    localparam [1:0] LOOKUP_TAG_READ = 2'd1;
    localparam [1:0] LOOKUP_TAG_COMPARE = 2'd2;
    localparam [1:0] LOOKUP_DECIDE = 2'd3;

    reg [1:0] lookup_state;
    reg [1:0] queue_head;
    reg [1:0] queue_tail;
    reg [2:0] queue_count;
    reg [31:0] queue_triangle [0:QUEUE_DEPTH-1];
    reg [1:0] queue_lane [0:QUEUE_DEPTH-1];
    reg [31:0] lookup_triangle;
    reg [1:0] lookup_lane;
    reg [TAG_WIDTH-1:0] lookup_read_tag;
    reg [TAG_WIDTH-1:0] lookup_read_way0_tag;
    reg [TAG_WIDTH-1:0] lookup_read_way1_tag;
    reg lookup_read_way0_valid;
    reg lookup_read_way1_valid;
    reg lookup_checked_hit;
    reg lookup_checked_hit_way;
    reg lookup_checked_victim_way;
    reg [SET_INDEX_WIDTH-1:0] lookup_checked_set;

    reg [TAG_WIDTH-1:0] cache_tag_way0 [0:CACHE_SETS-1];
    reg [TAG_WIDTH-1:0] cache_tag_way1 [0:CACHE_SETS-1];
    reg [CACHE_SETS-1:0] cache_valid_way0;
    reg [CACHE_SETS-1:0] cache_valid_way1;
    reg [CACHE_SETS-1:0] cache_lru_way;
    (* ram_style = "block" *) reg [DATA_WIDTH-1:0]
        cache_data [0:CACHE_WORDS-1];
    reg [CACHE_ADDR_WIDTH-1:0] cache_write_addr;
    reg [CACHE_ADDR_WIDTH-1:0] cache_read_addr;
    reg [DATA_WIDTH-1:0] cache_read_data;

    reg mshr_valid;
    reg mshr_issued;
    reg mshr_complete;
    reg mshr_error;
    reg [1:0] mshr_error_resp;
    reg [31:0] mshr_triangle;
    reg [SET_INDEX_WIDTH-1:0] mshr_set;
    reg mshr_way;
    reg [3:0] mshr_waiters;
    reg [3:0] mshr_fill_beat;
    reg mshr_fill_reset_pending;

    reg response_active;
    reg response_prime;
    reg response_data_valid;
    reg response_error;
    reg response_release_mshr;
    reg [1:0] response_lane;
    reg [SET_INDEX_WIDTH-1:0] response_set;
    reg response_way;
    reg [3:0] response_beat;
    reg [1:0] response_error_resp;

    function [1:0] first_waiter;
        input [3:0] waiter_mask;
        begin
            if (waiter_mask[0])
                first_waiter = 2'd0;
            else if (waiter_mask[1])
                first_waiter = 2'd1;
            else if (waiter_mask[2])
                first_waiter = 2'd2;
            else
                first_waiter = 2'd3;
        end
    endfunction

    function [CACHE_ADDR_WIDTH-1:0] cache_word_addr;
        input [SET_INDEX_WIDTH-1:0] set_index;
        input way;
        input [3:0] beat;
        reg [SET_INDEX_WIDTH:0] line_index;
        reg [CACHE_ADDR_WIDTH-1:0] line_base;
        begin
            line_index = {set_index, way};
            line_base = (line_index << 3) + (line_index << 1);
            cache_word_addr = line_base + beat;
        end
    endfunction

    wire queue_push =
        req_valid && queue_count < QUEUE_DEPTH && !flush;
    wire queue_pop =
        lookup_state == LOOKUP_IDLE && queue_count != 0 && !flush;
    wire [SET_INDEX_WIDTH-1:0] lookup_set =
        lookup_triangle[SET_INDEX_WIDTH+1:2];
    wire [TAG_WIDTH-1:0] lookup_tag =
        lookup_triangle[31:TAG_LSB];
    wire lookup_read_hit_way0 = lookup_read_way0_valid &&
        lookup_read_way0_tag == lookup_read_tag;
    wire lookup_read_hit_way1 = lookup_read_way1_valid &&
        lookup_read_way1_tag == lookup_read_tag;
    wire lookup_read_hit =
        lookup_read_hit_way0 || lookup_read_hit_way1;
    wire lookup_read_hit_way = !lookup_read_hit_way0;
    wire lookup_matches_mshr =
        mshr_valid && mshr_triangle == lookup_triangle;
    wire lookup_victim_way =
        !cache_valid_way0[lookup_set] ? 1'b0 :
        !cache_valid_way1[lookup_set] ? 1'b1 :
        cache_lru_way[lookup_set];
    wire [1:0] completion_lane = first_waiter(mshr_waiters);
    wire [3:0] completion_lane_mask = 4'b0001 << completion_lane;
    wire [3:0] completion_remaining =
        mshr_waiters & ~completion_lane_mask;
    wire completion_pending =
        mshr_valid && mshr_complete && mshr_waiters != 4'b0000;
    wire response_available = !response_active;
    wire lookup_coalesces_now =
        lookup_state == LOOKUP_DECIDE && !lookup_checked_hit &&
        lookup_matches_mshr;
    wire [3:0] lookup_lane_mask = 4'b0001 << lookup_lane;
    wire completion_response_starts =
        !response_active && completion_pending;
    wire [3:0] completion_remaining_with_join =
        completion_remaining |
        (lookup_coalesces_now ? lookup_lane_mask : 4'b0000);
    wire [3:0] active_fill_beat =
        mshr_fill_reset_pending ? 4'd0 : mshr_fill_beat;
    wire fill_last_expected = active_fill_beat == RECORD_BEATS - 1;
    wire fill_protocol_error =
        mem_read_rlast != fill_last_expected;
    wire fill_error_now = mshr_error ||
        mem_read_rresp != AXI_RESP_OKAY || fill_protocol_error;
    wire [1:0] fill_error_resp_now =
        mem_read_rresp != AXI_RESP_OKAY ? mem_read_rresp :
        fill_protocol_error ? AXI_RESP_SLVERR : mshr_error_resp;
    wire fill_finishes = mem_read_rvalid && mem_read_rready &&
        (mem_read_rlast || fill_last_expected);
    wire cache_write_en =
        mem_read_rvalid && mem_read_rready &&
        mem_read_rresp == AXI_RESP_OKAY && !mshr_error;

    assign req_grant = queue_push;
    assign rsp_lane = response_lane;
    assign rsp_data = cache_read_data;
    assign rsp_resp = response_error ? response_error_resp :
        AXI_RESP_OKAY;
    assign rsp_valid = response_active && response_data_valid;
    assign rsp_last = response_error ||
        response_beat == RECORD_BEATS - 1;
    wire setup_addr_valid;
    wire signed [63:0] setup_addr_value;
    wire setup_addr_pending = mshr_valid && !mshr_issued &&
        !mshr_complete;
    mygpu_s64_add_pipeline setup_record_addr_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(setup_addr_pending),
        .in_a(SETUP_BASE_ADDR),
        .in_b({{(ADDR_WIDTH-40){1'b0}}, mshr_triangle, 8'd0}),
        .out_valid(setup_addr_valid),
        .out_value(setup_addr_value)
    );
    assign mem_read_req = setup_addr_pending && setup_addr_valid;
    assign mem_read_addr = setup_addr_value;
    assign mem_read_rready =
        mshr_valid && mshr_issued && !mshr_complete;
    assign busy = lookup_state != LOOKUP_IDLE || queue_count != 0 ||
        mshr_valid || response_active;

    // The MSHR fixes set and way before the memory grant. Load the packed
    // ten-word line base while waiting, so only a register drives BRAM ADDR.
    // A stalled response holds its address; successive beats need no bubble.
    always @(posedge clk) begin
        if (!mshr_issued)
            cache_write_addr <= cache_word_addr(mshr_set, mshr_way, 4'd0);
        else if (mem_read_rvalid && mem_read_rready)
            cache_write_addr <= cache_write_addr + 1'b1;
    end

    always @(posedge clk) begin
        if (cache_write_en)
            cache_data[cache_write_addr] <= mem_read_rdata;
        cache_read_data <= cache_data[cache_read_addr];
    end

    // Payload is protected by the queue, lookup, and response control state.
    // Keeping it outside the reset-controlled FSM removes reset/flush muxing
    // from the setup-cache data path replicated across all four banks.
    always @(posedge clk) begin
        if (queue_push) begin
            queue_triangle[queue_tail] <= req_triangle;
            queue_lane[queue_tail] <= req_lane;
        end

        if (queue_pop) begin
            lookup_triangle <= queue_triangle[queue_head];
            lookup_lane <= queue_lane[queue_head];
        end

        if (lookup_state == LOOKUP_TAG_READ) begin
            lookup_read_tag <= lookup_tag;
            lookup_read_way0_tag <= cache_tag_way0[lookup_set];
            lookup_read_way1_tag <= cache_tag_way1[lookup_set];
            lookup_read_way0_valid <= cache_valid_way0[lookup_set];
            lookup_read_way1_valid <= cache_valid_way1[lookup_set];
            lookup_checked_victim_way <= lookup_victim_way;
            lookup_checked_set <= lookup_set;
        end

        if (lookup_state == LOOKUP_TAG_COMPARE)
            lookup_checked_hit_way <= lookup_read_hit_way;

        if (!flush && mem_read_rvalid && mem_read_rready &&
            fill_finishes && !fill_error_now) begin
            if (mshr_way)
                cache_tag_way1[mshr_set] <=
                    mshr_triangle[31:TAG_LSB];
            else
                cache_tag_way0[mshr_set] <=
                    mshr_triangle[31:TAG_LSB];
            cache_lru_way[mshr_set] <= !mshr_way;
        end

        if (!flush && !response_active && completion_pending) begin
            response_lane <= completion_lane;
            response_set <= mshr_set;
            response_way <= mshr_way;
            response_error_resp <= mshr_error_resp;
        end

        if (!flush && lookup_state == LOOKUP_DECIDE &&
            lookup_checked_hit && response_available &&
            !completion_pending) begin
            response_lane <= lookup_lane;
            response_set <= lookup_checked_set;
            response_way <= lookup_checked_hit_way;
            response_error_resp <= AXI_RESP_OKAY;
            cache_lru_way[lookup_checked_set] <=
                !lookup_checked_hit_way;
        end

        if (!flush && lookup_state == LOOKUP_DECIDE &&
            !lookup_checked_hit && !lookup_matches_mshr &&
            !mshr_valid) begin
            mshr_triangle <= lookup_triangle;
            mshr_set <= lookup_checked_set;
            mshr_way <= lookup_checked_victim_way;
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            lookup_state <= LOOKUP_IDLE;
            queue_head <= 2'd0;
            queue_tail <= 2'd0;
            queue_count <= 3'd0;
            lookup_checked_hit <= 1'b0;
            cache_valid_way0 <= {CACHE_SETS{1'b0}};
            cache_valid_way1 <= {CACHE_SETS{1'b0}};
            cache_read_addr <= {CACHE_ADDR_WIDTH{1'b0}};
            mshr_valid <= 1'b0;
            mshr_issued <= 1'b0;
            mshr_complete <= 1'b0;
            mshr_error <= 1'b0;
            mshr_error_resp <= AXI_RESP_OKAY;
            mshr_waiters <= 4'b0000;
            mshr_fill_beat <= 4'd0;
            mshr_fill_reset_pending <= 1'b0;
            response_active <= 1'b0;
            response_prime <= 1'b0;
            response_data_valid <= 1'b0;
            response_error <= 1'b0;
            response_release_mshr <= 1'b0;
            response_beat <= 4'd0;
            hit_event <= 1'b0;
            miss_event <= 1'b0;
            fill_event <= 1'b0;
            coalesced_event <= 1'b0;
        end else begin
            hit_event <= 1'b0;
            miss_event <= 1'b0;
            fill_event <= 1'b0;
            coalesced_event <= 1'b0;

            if (flush) begin
                lookup_state <= LOOKUP_IDLE;
                queue_head <= 2'd0;
                queue_tail <= 2'd0;
                queue_count <= 3'd0;
                cache_valid_way0 <= {CACHE_SETS{1'b0}};
                cache_valid_way1 <= {CACHE_SETS{1'b0}};
                mshr_valid <= 1'b0;
                mshr_issued <= 1'b0;
                mshr_complete <= 1'b0;
                mshr_waiters <= 4'b0000;
                mshr_fill_reset_pending <= 1'b0;
                response_active <= 1'b0;
                response_data_valid <= 1'b0;
            end else begin
                if (queue_push) begin
                    queue_tail <= queue_tail + 2'd1;
                end
                if (queue_pop) begin
                    lookup_state <= LOOKUP_TAG_READ;
                    queue_head <= queue_head + 2'd1;
                end
                case ({queue_push, queue_pop})
                    2'b10: queue_count <= queue_count + 3'd1;
                    2'b01: queue_count <= queue_count - 3'd1;
                    default: begin end
                endcase

                if (mem_read_grant)
                    mshr_issued <= 1'b1;

                if (mshr_fill_reset_pending) begin
                    mshr_fill_beat <= 4'd0;
                    mshr_fill_reset_pending <= 1'b0;
                end

                if (mem_read_rvalid && mem_read_rready) begin
                    if (mem_read_rresp != AXI_RESP_OKAY ||
                        fill_protocol_error) begin
                        mshr_error <= 1'b1;
                        mshr_error_resp <= fill_error_resp_now;
                    end
                    if (fill_finishes) begin
                        mshr_complete <= 1'b1;
                        if (!fill_error_now) begin
                            if (mshr_way) begin
                                cache_valid_way1[mshr_set] <= 1'b1;
                            end else begin
                                cache_valid_way0[mshr_set] <= 1'b1;
                            end
                            fill_event <= 1'b1;
                        end
                    end else begin
                        mshr_fill_beat <= active_fill_beat + 4'd1;
                    end
                end

                if (response_active) begin
                    if (response_prime) begin
                        response_prime <= 1'b0;
                        response_data_valid <= 1'b1;
                    end else if (response_data_valid) begin
                        if (response_error ||
                            response_beat == RECORD_BEATS - 1) begin
                            response_active <= 1'b0;
                            response_data_valid <= 1'b0;
                            // A lookup may join this completed miss on the same
                            // cycle as the final response beat. Keep the MSHR
                            // alive so that accepted request receives its own
                            // response after the current lane.
                            if (response_release_mshr &&
                                !lookup_coalesces_now) begin
                                mshr_valid <= 1'b0;
                                mshr_issued <= 1'b0;
                                mshr_complete <= 1'b0;
                            end
                        end else begin
                            response_beat <= response_beat + 4'd1;
                            response_data_valid <= 1'b0;
                            response_prime <= 1'b1;
                            cache_read_addr <= cache_word_addr(
                                response_set, response_way,
                                response_beat + 4'd1);
                        end
                    end
                end else if (completion_pending) begin
                    response_active <= 1'b1;
                    response_prime <= !mshr_error;
                    response_data_valid <= mshr_error;
                    response_error <= mshr_error;
                    response_release_mshr <=
                        completion_remaining_with_join == 4'b0000;
                    response_beat <= 4'd0;
                    mshr_waiters <= completion_remaining_with_join;
                    if (!mshr_error)
                        cache_read_addr <= cache_word_addr(
                            mshr_set, mshr_way, 4'd0);
                end

                case (lookup_state)
                    LOOKUP_IDLE: begin end
                    // Capture LUTRAM tags before comparing them. Keeping the
                    // memory read and wide equality test in separate cycles
                    // avoids combining RAMD32, carry-chain and hit-select
                    // delays on the 400 MHz setup-cache path.
                    LOOKUP_TAG_READ: begin
                        lookup_state <= LOOKUP_TAG_COMPARE;
                    end
                    LOOKUP_TAG_COMPARE: begin
                        lookup_checked_hit <= lookup_read_hit;
                        lookup_state <= LOOKUP_DECIDE;
                    end
                    LOOKUP_DECIDE: begin
                        if (lookup_checked_hit) begin
                            if (response_available &&
                                !completion_pending) begin
                                response_active <= 1'b1;
                                response_prime <= 1'b1;
                                response_data_valid <= 1'b0;
                                response_error <= 1'b0;
                                response_release_mshr <= 1'b0;
                                response_beat <= 4'd0;
                                cache_read_addr <= cache_word_addr(
                                    lookup_checked_set,
                                    lookup_checked_hit_way, 4'd0);
                                hit_event <= 1'b1;
                                lookup_state <= LOOKUP_IDLE;
                            end
                        end else if (lookup_matches_mshr) begin
                            // If a response starts in this cycle, its waiter
                            // update above already includes this lane. During
                            // an active response, clear the release decision
                            // made when that response started.
                            if (!completion_response_starts)
                                mshr_waiters[lookup_lane] <= 1'b1;
                            response_release_mshr <= 1'b0;
                            miss_event <= 1'b1;
                            coalesced_event <= 1'b1;
                            lookup_state <= LOOKUP_IDLE;
                        end else if (!mshr_valid) begin
                            mshr_valid <= 1'b1;
                            mshr_issued <= 1'b0;
                            mshr_complete <= 1'b0;
                            mshr_error <= 1'b0;
                            mshr_error_resp <= AXI_RESP_OKAY;
                            mshr_waiters <= 4'b0001 << lookup_lane;
                            mshr_fill_reset_pending <= 1'b1;
                            if (lookup_checked_victim_way)
                                cache_valid_way1[lookup_checked_set] <= 1'b0;
                            else
                                cache_valid_way0[lookup_checked_set] <= 1'b0;
                            miss_event <= 1'b1;
                            lookup_state <= LOOKUP_IDLE;
                        end
                    end
                    default: lookup_state <= LOOKUP_IDLE;
                endcase
            end
        end
    end

endmodule
