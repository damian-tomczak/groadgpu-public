`timescale 1ns / 1ps

module mygpu_texture_clock_bridge #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer CACHE_INDEX_WIDTH = 10,
    parameter integer REQUEST_FIFO_ADDR_WIDTH = 3,
    parameter integer RESPONSE_FIFO_ADDR_WIDTH = 4,
    parameter integer MEM_REQUEST_FIFO_ADDR_WIDTH = 3,
    parameter integer MEM_RESPONSE_FIFO_ADDR_WIDTH = 4,
    parameter integer FURY_PROFILE = 0
) (
    input wire gpu_clk,
    input wire gpu_resetn,
    input wire tmu_clk,
    input wire tmu_resetn,

    input wire flush,
    input wire [127:0] texture_descriptor,
    input wire descriptor_valid,
    output wire descriptor_ready,

    input wire req_valid,
    output wire req_ready,
    input wire [3:0] req_mask,
    input wire signed [31:0] req_u0,
    input wire signed [31:0] req_v0,
    input wire signed [31:0] req_u1,
    input wire signed [31:0] req_v1,
    input wire signed [31:0] req_u2,
    input wire signed [31:0] req_v2,
    input wire signed [31:0] req_u3,
    input wire signed [31:0] req_v3,

    output wire rsp_valid,
    output wire rsp_error,
    output wire [31:0] rsp_texel0,
    output wire [31:0] rsp_texel1,
    output wire [31:0] rsp_texel2,
    output wire [31:0] rsp_texel3,
    output wire [31:0] rsp_debug,

    output wire mem_read_req,
    output wire [ADDR_WIDTH-1:0] mem_read_addr,
    input wire mem_read_grant,
    input wire [DATA_WIDTH-1:0] mem_read_rdata,
    input wire [1:0] mem_read_rresp,
    input wire mem_read_rvalid,
    output wire mem_read_rready,

    output wire [31:0] debug_hits,
    output wire [31:0] debug_misses,
    output wire [31:0] debug_fills,
    output wire [31:0] debug_flushes,
    output wire [31:0] debug_mshr_allocations,
    output wire [31:0] debug_mshr_coalesces,
    output wire [31:0] debug_hit_under_miss_cycles,
    output wire [31:0] debug_mshr_max_occupancy
);

    // A primitive descriptor is inserted as an ordered token before its quad
    // requests.  The TMU therefore keeps one active descriptor, as FuryGPU
    // does, instead of copying 128 configuration bits into every FIFO entry.
    localparam integer CACHE_REQUEST_WIDTH = 4 + 8 * 32;
    localparam integer REQUEST_WIDTH = 1 + CACHE_REQUEST_WIDTH;
    localparam integer RESPONSE_WIDTH = 1 + 32 + 4 * 32;
    localparam integer MEM_RESPONSE_WIDTH = 2 + DATA_WIDTH;
    localparam integer RESPONSE_STAGE_DEPTH = 4;
    localparam integer TEXTURE_ADDR_WIDTH = 32;

    wire [REQUEST_WIDTH-1:0] request_fifo_data;
    wire request_fifo_valid;
    wire request_fifo_ready;
    wire request_fifo_write_ready;
    wire request_gpu_input_valid = descriptor_valid || req_valid;
    wire [REQUEST_WIDTH-1:0] request_gpu_input_data = descriptor_valid ?
        {1'b1, 132'd0, texture_descriptor} :
        {1'b0, req_mask, req_u0, req_v0, req_u1, req_v1,
         req_u2, req_v2, req_u3, req_v3};
    (* DONT_TOUCH = "TRUE" *) reg [REQUEST_WIDTH-1:0]
        request_gpu_stage_data;
    (* KEEP = "TRUE", max_fanout = 8 *) reg request_gpu_stage_valid;
    wire request_gpu_stage_ready =
        !request_gpu_stage_valid || request_fifo_write_ready;
    // A source-local elastic register separates the async FIFO BRAM output
    // from the ordered request queue. Keeping this register prevents a
    // 261-bit BRAM-to-backend route from consuming most of a 480 MHz cycle.
    (* DONT_TOUCH = "TRUE" *) reg [REQUEST_WIDTH-1:0]
        request_ingress_data;
    reg request_ingress_valid;
    reg [REQUEST_WIDTH-1:0] request_stage_data0;
    reg [REQUEST_WIDTH-1:0] request_stage_data1;
    // Slot-valid bits are the queue state. Keeping head validity independent
    // from an encoded occupancy counter removes a count decoder from the
    // cache-request FIFO's 260-bit clock-enable path.
    (* max_fanout = 16 *) reg request_stage_valid0;
    reg request_stage_valid1;
    // Store the token kind beside each queue slot.  The head sample-valid bit
    // is a narrow, replicable launch point for the cache FIFO; deriving it
    // from the occupancy counter and the 261-bit payload made that counter
    // drive every payload clock enable at 480 MHz.
    (* max_fanout = 32 *) reg request_stage_sample0;
    reg request_stage_sample1;
    wire [REQUEST_WIDTH-1:0] request_stage_data = request_stage_data0;
    wire request_stage_valid = request_stage_valid0;
    wire request_stage_is_descriptor = request_stage_valid &&
        !request_stage_sample0;
    wire [REQUEST_WIDTH-1:0] request_dispatch_data;
    wire request_dispatch_valid;
    wire request_dispatch_is_descriptor = request_dispatch_valid &&
        request_dispatch_data[REQUEST_WIDTH-1];
    wire request_dispatch_input_ready_local;
    wire request_dispatch_input_ready_upstream;
    wire request_consumer_ready;
    (* KEEP = "TRUE", max_fanout = 16 *)
    reg sample_dispatch_permit_q;
    (* KEEP = "TRUE", max_fanout = 16 *)
    reg descriptor_dispatch_permit_q;
    wire request_stage_space = !request_stage_valid1;
    wire request_ingress_pop = request_ingress_valid &&
        request_stage_space;
    wire request_ingress_push = request_fifo_valid && request_fifo_ready;
    wire request_stage_push = request_ingress_pop;
    wire request_stage_pop = request_stage_valid &&
        request_dispatch_input_ready_upstream;
    wire request_dispatch_pop = request_dispatch_valid &&
        request_consumer_ready;
    reg descriptor_update_tmu;
    reg descriptor_commit_pending;
    reg [15:0] descriptor_data_base_low_q;
    reg descriptor_data_base_carry_q;
    reg [15:0] descriptor_data_base_high_q;
    reg [TEXTURE_ADDR_WIDTH-1:0] active_texture_data_base;
    wire sample_stage_pop = request_dispatch_valid &&
        !request_dispatch_is_descriptor && request_consumer_ready;
    reg [127:0] active_texture_descriptor;

    wire [RESPONSE_WIDTH-1:0] cache_response_data;
    (* DONT_TOUCH = "TRUE" *) reg [RESPONSE_WIDTH-1:0]
        cache_response_pipe_data;
    reg cache_response_pipe_valid;
    wire [RESPONSE_WIDTH-1:0] response_fifo_write_data;
    wire response_fifo_write_ready;
    wire response_egress_input_ready;
    wire response_egress_input_ready_replica;
    wire response_egress_valid;
    wire [RESPONSE_WIDTH-1:0] response_egress_data;
    wire response_fifo_accept =
        response_egress_valid && response_fifo_write_ready;
    wire [RESPONSE_WIDTH-1:0] response_fifo_read_data;
    wire response_fifo_read_valid;
    reg [RESPONSE_WIDTH-1:0] response_gpu_data;
    reg response_gpu_valid;
    reg [RESPONSE_WIDTH-1:0] response_stage_data [0:RESPONSE_STAGE_DEPTH-1];
    (* max_fanout = 32 *) reg [RESPONSE_STAGE_DEPTH-1:0] response_stage_occupied;
    reg [2:0] response_reservation_count;
    wire response_stage_valid = response_stage_occupied[0];
    wire response_stage_pop =
        response_stage_valid && response_egress_input_ready_replica;
    wire response_stage_push;
    wire [2:0] response_reservation_count_next =
        sample_stage_pop && !response_fifo_accept ?
            response_reservation_count + 3'd1 :
        !sample_stage_pop && response_fifo_accept ?
            response_reservation_count - 3'd1 :
            response_reservation_count;
    wire descriptor_commit_pending_next = request_dispatch_pop &&
        request_dispatch_is_descriptor;
    wire descriptor_update_tmu_next = descriptor_commit_pending;
    wire descriptor_pipeline_idle_next =
        !descriptor_commit_pending_next && !descriptor_update_tmu_next;

    wire [TEXTURE_ADDR_WIDTH-1:0] mem_request_fifo_data;
    wire mem_request_fifo_valid;
    wire mem_request_fifo_ready;
    wire [TEXTURE_ADDR_WIDTH-1:0] mem_request_enqueue_data;
    wire mem_request_enqueue_valid;
    wire mem_request_enqueue_ready;
    wire mem_request_enqueue_ready_replica_unused;
    wire mem_request_fifo_write_ready;
    wire [TEXTURE_ADDR_WIDTH-1:0] mem_request_stage_data;
    wire mem_request_stage_valid;
    wire mem_request_stage_ready;
    reg [TEXTURE_ADDR_WIDTH-1:0] mem_request_stage_data_q;
    reg mem_request_stage_valid_q;

    wire [MEM_RESPONSE_WIDTH-1:0] mem_response_fifo_data;
    wire mem_response_fifo_valid;
    wire mem_response_fifo_ready;
    wire cache_mem_read_rready;
    wire [MEM_RESPONSE_WIDTH-1:0] mem_response_stage_data;
    wire mem_response_stage_valid;
    reg [MEM_RESPONSE_WIDTH-1:0] mem_response_stage_data0_q;
    reg [MEM_RESPONSE_WIDTH-1:0] mem_response_stage_data1_q;
    reg mem_response_stage_read_q;
    reg mem_response_stage_write_q;
    reg [1:0] mem_response_stage_count_q;
    reg mem_response_stage_ready_q;

    reg flush_toggle;
    (* ASYNC_REG = "TRUE" *) reg flush_toggle_tmu_sync1;
    (* ASYNC_REG = "TRUE" *) reg flush_toggle_tmu_sync2;
    reg flush_toggle_tmu_q;
    (* max_fanout = 32 *) reg tmu_flush;

    wire cache_req_ready;
    wire [CACHE_REQUEST_WIDTH-1:0] cache_request_data;
    wire cache_request_valid;
    wire cache_request_input_ready;
    wire cache_request_input_ready_upstream;
    wire cache_request_resetn = tmu_resetn && !tmu_flush;
    reg [CACHE_REQUEST_WIDTH-1:0] cache_request_ingress_data;
    reg cache_request_ingress_valid;
    // Keep the storage-local valid state away from the distant ordered queue.
    // The preserved copy is updated by a cycle-identical READY replica and can
    // therefore be placed beside the request-stage control without adding a
    // protocol cycle to the 480 MHz path.
    (* KEEP = "TRUE", DONT_TOUCH = "TRUE" *)
    reg cache_request_ingress_valid_upstream;
    wire cache_request_ingress_ready_local =
        !cache_request_ingress_valid || cache_request_input_ready;
    wire cache_request_ingress_ready_upstream =
        !cache_request_ingress_valid_upstream ||
        cache_request_input_ready_upstream;
    wire cache_rsp_valid;
    wire cache_rsp_error;
    wire [31:0] cache_rsp_texel0;
    wire [31:0] cache_rsp_texel1;
    wire [31:0] cache_rsp_texel2;
    wire [31:0] cache_rsp_texel3;
    wire [31:0] cache_rsp_debug;
    wire cache_mem_read_req;
    wire [TEXTURE_ADDR_WIDTH-1:0] cache_mem_read_addr;
    wire cache_mem_read_grant;
    wire [31:0] cache_debug_hits;
    wire [31:0] cache_debug_misses;
    wire [31:0] cache_debug_fills;
    wire [31:0] cache_debug_flushes;
    wire [31:0] cache_debug_mshr_allocations;
    wire [31:0] cache_debug_mshr_coalesces;
    wire [31:0] cache_debug_hit_under_miss_cycles;
    wire [31:0] cache_debug_mshr_max_occupancy;

    assign response_stage_push = cache_response_pipe_valid;
    wire request_texture_indexed = active_texture_descriptor[127];
    wire [TEXTURE_ADDR_WIDTH-1:0] request_texture_resource_base =
        active_texture_descriptor[TEXTURE_ADDR_WIDTH-1:0];
    wire [TEXTURE_ADDR_WIDTH-1:0] request_texture_data_base =
        active_texture_data_base;
    wire [16:0] descriptor_data_base_low_sum =
        {1'b0, request_dispatch_data[15:0]} +
        (request_dispatch_data[127] ? 17'd1024 : 17'd0);
    wire [16:0] descriptor_data_base_high_sum =
        {1'b0, descriptor_data_base_high_q} +
        {{16{1'b0}}, descriptor_data_base_carry_q};

    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_hits_sync1;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_hits_sync2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_misses_sync1;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_misses_sync2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_fills_sync1;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_fills_sync2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_flushes_sync1;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_flushes_sync2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_mshr_allocations_sync1;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_mshr_allocations_sync2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_mshr_coalesces_sync1;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_mshr_coalesces_sync2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_hit_under_miss_sync1;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_hit_under_miss_sync2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_mshr_max_occupancy_sync1;
    (* ASYNC_REG = "TRUE" *) reg [31:0] debug_mshr_max_occupancy_sync2;

    always @(posedge gpu_clk) begin
        if (!gpu_resetn) begin
            flush_toggle <= 1'b0;
        end else begin
            if (flush)
                flush_toggle <= ~flush_toggle;
        end
    end

    // Debug counters are observational and are never consumed by the render
    // datapath. Let their two-stage CDC chains run continuously so the GPU
    // reset tree only reaches functional control state, not 512 counter bits.
    always @(posedge gpu_clk) begin
        debug_hits_sync1 <= cache_debug_hits;
        debug_hits_sync2 <= debug_hits_sync1;
        debug_misses_sync1 <= cache_debug_misses;
        debug_misses_sync2 <= debug_misses_sync1;
        debug_fills_sync1 <= cache_debug_fills;
        debug_fills_sync2 <= debug_fills_sync1;
        debug_flushes_sync1 <= cache_debug_flushes;
        debug_flushes_sync2 <= debug_flushes_sync1;
        debug_mshr_allocations_sync1 <= cache_debug_mshr_allocations;
        debug_mshr_allocations_sync2 <= debug_mshr_allocations_sync1;
        debug_mshr_coalesces_sync1 <= cache_debug_mshr_coalesces;
        debug_mshr_coalesces_sync2 <= debug_mshr_coalesces_sync1;
        debug_hit_under_miss_sync1 <= cache_debug_hit_under_miss_cycles;
        debug_hit_under_miss_sync2 <= debug_hit_under_miss_sync1;
        debug_mshr_max_occupancy_sync1 <= cache_debug_mshr_max_occupancy;
        debug_mshr_max_occupancy_sync2 <=
            debug_mshr_max_occupancy_sync1;
    end

    // Descriptor tokens precede their sample requests in the ordered FIFO.
    // Commit the indexed-data base through two 16-bit carry limbs before
    // releasing samples. This keeps a 32/64-bit address adder and the wide
    // descriptor ring out of the 480 MHz TMU input path.
    always @(posedge tmu_clk) begin
        if (request_dispatch_pop && request_dispatch_is_descriptor) begin
            active_texture_descriptor <= request_dispatch_data[127:0];
            descriptor_data_base_low_q <=
                descriptor_data_base_low_sum[15:0];
            descriptor_data_base_carry_q <=
                descriptor_data_base_low_sum[16];
            descriptor_data_base_high_q <=
                request_dispatch_data[31:16];
        end
        if (descriptor_commit_pending)
            active_texture_data_base <= {
                descriptor_data_base_high_sum[15:0],
                descriptor_data_base_low_q
            };
    end

    always @(posedge tmu_clk) begin
        if (!tmu_resetn || tmu_flush) begin
            descriptor_commit_pending <= 1'b0;
            descriptor_update_tmu <= 1'b0;
            // Reset/flush also empties every request and response stage, so the
            // first post-reset token may be accepted without an artificial
            // bubble. These values match the empty next-state predicates.
            sample_dispatch_permit_q <= 1'b1;
            descriptor_dispatch_permit_q <= 1'b1;
        end else begin
            descriptor_update_tmu <= descriptor_update_tmu_next;
            descriptor_commit_pending <= descriptor_commit_pending_next;
            // Predict the state visible after this edge. These local bits are
            // therefore safe permits for the next cycle: a fourth response
            // reservation cannot overrun the four-entry stage, and a sample
            // cannot pass either cycle of a descriptor commit.
            sample_dispatch_permit_q <= descriptor_pipeline_idle_next &&
                response_reservation_count_next < RESPONSE_STAGE_DEPTH;
            descriptor_dispatch_permit_q <=
                descriptor_pipeline_idle_next &&
                response_reservation_count_next == 3'd0;
        end
    end

    // The resettable ingress-valid bit and queue occupancy are the visibility
    // guards for these three wide slots. The ordered stage is a shift queue,
    // so its head payload is always data0: a one-bit ring pointer can no
    // longer select 261 data bits and then qualify the next stage's enables.
    always @(posedge tmu_clk) begin
        if (request_ingress_push)
            request_ingress_data <= request_fifo_data;

        if (!tmu_resetn) begin
            request_stage_sample0 <= 1'b0;
            request_stage_sample1 <= 1'b0;
            request_stage_valid0 <= 1'b0;
            request_stage_valid1 <= 1'b0;
        end else begin
            case ({request_stage_push, request_stage_pop})
                2'b10: begin
                    if (!request_stage_valid0) begin
                        request_stage_data0 <= request_ingress_data;
                        request_stage_sample0 <=
                            !request_ingress_data[REQUEST_WIDTH-1];
                        request_stage_valid0 <= 1'b1;
                    end else begin
                        request_stage_data1 <= request_ingress_data;
                        request_stage_sample1 <=
                            !request_ingress_data[REQUEST_WIDTH-1];
                        request_stage_valid1 <= 1'b1;
                    end
                end
                2'b01: begin
                    if (request_stage_valid1) begin
                        request_stage_data0 <= request_stage_data1;
                        request_stage_sample0 <= request_stage_sample1;
                        request_stage_valid1 <= 1'b0;
                    end else begin
                        request_stage_sample0 <= 1'b0;
                        request_stage_valid0 <= 1'b0;
                    end
                end
                2'b11: begin
                    // With one resident token, retire data0 and replace it
                    // with the ingress token in the same cycle.
                    request_stage_data0 <= request_ingress_data;
                    request_stage_sample0 <=
                        !request_ingress_data[REQUEST_WIDTH-1];
                end
                default: begin end
            endcase
        end
    end

    always @(posedge tmu_clk) begin
        if (!tmu_resetn) begin
            flush_toggle_tmu_sync1 <= 1'b0;
            flush_toggle_tmu_sync2 <= 1'b0;
            flush_toggle_tmu_q <= 1'b0;
            tmu_flush <= 1'b0;
            request_ingress_valid <= 1'b0;
        end else begin
            flush_toggle_tmu_sync1 <= flush_toggle;
            flush_toggle_tmu_sync2 <= flush_toggle_tmu_sync1;
            flush_toggle_tmu_q <= flush_toggle_tmu_sync2;
            tmu_flush <= flush_toggle_tmu_sync2 ^ flush_toggle_tmu_q;

            case ({request_ingress_push, request_ingress_pop})
                2'b10: request_ingress_valid <= 1'b1;
                2'b01: request_ingress_valid <= 1'b0;
                default: begin end
            endcase
        end
    end

    assign debug_hits = debug_hits_sync2;
    assign debug_misses = debug_misses_sync2;
    assign debug_fills = debug_fills_sync2;
    assign debug_flushes = debug_flushes_sync2;
    assign debug_mshr_allocations = debug_mshr_allocations_sync2;
    assign debug_mshr_coalesces = debug_mshr_coalesces_sync2;
    assign debug_hit_under_miss_cycles = debug_hit_under_miss_sync2;
    assign debug_mshr_max_occupancy = debug_mshr_max_occupancy_sync2;

    // Insert one replaceable GPU-clock register between the lane's quad BRAM
    // and the asynchronous request FIFO BRAM. It preserves descriptor/sample
    // order and one-token-per-cycle throughput while removing a physical
    // BRAM-to-BRAM path from the 400 MHz domain.
    always @(posedge gpu_clk) begin
        if (!gpu_resetn) begin
            request_gpu_stage_valid <= 1'b0;
        end else if (request_gpu_stage_ready) begin
            request_gpu_stage_valid <= request_gpu_input_valid;
            if (request_gpu_input_valid)
                request_gpu_stage_data <= request_gpu_input_data;
        end
    end

    mygpu_async_fifo #(
        .WIDTH(REQUEST_WIDTH),
        .ADDR_WIDTH(REQUEST_FIFO_ADDR_WIDTH)
    ) request_fifo (
        .wr_clk(gpu_clk),
        .wr_resetn(gpu_resetn),
        .wr_valid(request_gpu_stage_valid),
        .wr_ready(request_fifo_write_ready),
        .wr_data(request_gpu_stage_data),
        .rd_clk(tmu_clk),
        .rd_resetn(tmu_resetn),
        .rd_valid(request_fifo_valid),
        .rd_ready(request_fifo_ready),
        .rd_data(request_fifo_data)
    );

    // Decouple cache admission from the ordered request queue. The cache's
    // ready signal contains context, miss and frontend state, while this
    // FIFO exposes an occupancy-only ready signal upstream. This is the
    // registered queue boundary needed to sustain one sample per TMU cycle
    // without routing cache state into the request-stage occupancy bits.
    // First capture the ordered sample in a one-entry replaceable ingress.
    // Descriptor barriers and response-credit state now terminate at this
    // compact stage instead of driving all 260 payload enables in the cache
    // request FIFO. It still retires and replaces one sample every TMU clock.
    always @(posedge tmu_clk) begin
        if (!cache_request_resetn) begin
            cache_request_ingress_valid <= 1'b0;
            cache_request_ingress_valid_upstream <= 1'b0;
        end else begin
            if (cache_request_ingress_ready_local) begin
                cache_request_ingress_valid <= sample_stage_pop;
                cache_request_ingress_data <=
                    request_dispatch_data[CACHE_REQUEST_WIDTH-1:0];
            end
            if (cache_request_ingress_ready_upstream)
                cache_request_ingress_valid_upstream <= sample_stage_pop;
        end
    end

    (* DONT_TOUCH = "TRUE" *) mygpu_elastic_fifo2 #(
        .WIDTH(CACHE_REQUEST_WIDTH),
        .READY_REPLICA(1),
        .PAYLOAD_CONTROL_REPLICAS(8),
        .CIRCULAR_PAYLOAD(1)
    ) cache_request_stage (
        .clk(tmu_clk),
        .resetn(cache_request_resetn),
        .s_data(cache_request_ingress_data),
        .s_valid(cache_request_ingress_valid),
        .s_ready(cache_request_input_ready),
        .s_ready_replica(cache_request_input_ready_upstream),
        .m_data(cache_request_data),
        .m_valid(cache_request_valid),
        .m_ready(cache_req_ready)
    );

    // Ordered descriptor/sample tokens first enter a local two-entry dispatch
    // queue. Its registered READY replica is the only downstream signal that
    // controls the 261-bit ordered-stage payload enables. Cache admission,
    // response credits and descriptor barriers can stall the dispatch head,
    // but can no longer form a same-cycle path back into request_stage_data0.
    // The second slot preserves one-token-per-cycle steady-state throughput;
    // only recovery from a completely full stalled queue inserts a bubble.
    (* DONT_TOUCH = "TRUE" *) mygpu_elastic_fifo2 #(
        .WIDTH(REQUEST_WIDTH),
        .READY_REPLICA(1)
    ) request_dispatch_stage (
        .clk(tmu_clk),
        .resetn(tmu_resetn && !tmu_flush),
        .s_data(request_stage_data),
        .s_valid(request_stage_valid),
        .s_ready(request_dispatch_input_ready_local),
        .s_ready_replica(request_dispatch_input_ready_upstream),
        .m_data(request_dispatch_data),
        .m_valid(request_dispatch_valid),
        .m_ready(request_consumer_ready)
    );

    // A two-entry ring isolates cache backpressure from the async FIFO's BRAM
    // enable. Its replicated READY state drives only the distant ordered-queue
    // control, while the original copy remains local to the FIFO storage.
    // It still retires and replaces one request per TMU clock in steady state;
    // only recovery from a full, stalled stage bubbles.
    // Descriptor tokens are ordered with quads in this FIFO. Do not replace
    // the active descriptor until every response reserved by the previous
    // primitive has left the local response queue. The reservation counter is
    // the single ordered barrier: it covers cache work, the response pipeline
    // and local staging from sample admission through async-FIFO admission.
    // Keeping queue occupancy out of this condition prevents a distant TMU
    // response counter from driving the enables of all 261 request bits. The
    // registered permits use next-state credits, preserving one request per
    // TMU clock without a stale-credit overflow.
    assign request_consumer_ready = request_dispatch_is_descriptor ?
        descriptor_dispatch_permit_q :
        (sample_dispatch_permit_q &&
         cache_request_ingress_ready_upstream);
    // When the ingress register is consumed, the next FIFO word may replace it
    // in the same cycle. Steady-state throughput therefore remains one request
    // per TMU clock despite the added physical register boundary.
    assign request_fifo_ready = !request_ingress_valid ||
        request_ingress_pop;
    assign descriptor_ready = request_gpu_stage_ready;
    assign req_ready = request_gpu_stage_ready && !descriptor_valid;

    assign cache_response_data = {
        cache_rsp_error,
        cache_rsp_debug,
        cache_rsp_texel0,
        cache_rsp_texel1,
        cache_rsp_texel2,
        cache_rsp_texel3
    };
    assign response_fifo_write_data = response_egress_data;

    // Register cache completion at the cache boundary before feeding the
    // elastic response queue. In a placed four-TMU design the queue is pulled
    // toward its async FIFO while the cache remains near its URAMs; this stage
    // cuts that long route without changing the one-response-per-cycle rate.
    always @(posedge tmu_clk) begin
        if (cache_rsp_valid)
            cache_response_pipe_data <= cache_response_data;
    end

    always @(posedge tmu_clk) begin
        if (!tmu_resetn || tmu_flush) begin
            cache_response_pipe_valid <= 1'b0;
        end else begin
            if (response_stage_push)
                cache_response_pipe_valid <= 1'b0;
            if (cache_rsp_valid) begin
                cache_response_pipe_valid <= 1'b1;
            end
        end
    end

    // Valid entries form a prefix starting at slot zero. Each wide slot has
    // a local occupancy bit. It holds only while occupied and the output
    // stalls. Empty slots may sample a payload before it becomes valid.
    genvar response_slot;
    generate
        for (response_slot = 0; response_slot < RESPONSE_STAGE_DEPTH;
             response_slot = response_slot + 1) begin : response_slots
            wire [RESPONSE_WIDTH-1:0] next_data;
            if (response_slot + 1 < RESPONSE_STAGE_DEPTH) begin : with_successor
                assign next_data = response_stage_occupied[response_slot+1] ?
                    response_stage_data[response_slot+1] : cache_response_pipe_data;
            end else begin : tail
                assign next_data = cache_response_pipe_data;
            end

            always @(posedge tmu_clk) begin
                if (response_egress_input_ready_replica ||
                    !response_stage_occupied[response_slot])
                    response_stage_data[response_slot] <= next_data;
            end
        end
    endgenerate

    always @(posedge tmu_clk) begin
        if (!tmu_resetn || tmu_flush) begin
            response_stage_occupied <= 'b0;
            response_reservation_count <= 3'd0;
        end else begin
            response_reservation_count <= response_reservation_count_next;
            case ({response_stage_push, response_stage_pop})
                2'b10: response_stage_occupied <=
                    {response_stage_occupied[RESPONSE_STAGE_DEPTH-2:0], 1'b1};
                2'b01: response_stage_occupied <= response_stage_occupied >> 1;
                default: begin end
            endcase
        end
    end

    // A registered-ready queue isolates the four-entry TMU response stage
    // from the asynchronous FIFO full flag. It preserves one response per
    // clock in steady state while ending the long wr_full-to-wide-queue CE
    // path at a compact local occupancy register.
    mygpu_elastic_fifo2 #(
        .WIDTH(RESPONSE_WIDTH),
        .READY_REPLICA(1)
    ) response_egress_stage (
        .clk(tmu_clk),
        .resetn(cache_request_resetn),
        .s_data(response_stage_data[0]),
        .s_valid(response_stage_valid),
        .s_ready(response_egress_input_ready),
        .s_ready_replica(response_egress_input_ready_replica),
        .m_data(response_egress_data),
        .m_valid(response_egress_valid),
        .m_ready(response_fifo_write_ready)
    );

    mygpu_async_fifo #(
        .WIDTH(RESPONSE_WIDTH),
        .ADDR_WIDTH(RESPONSE_FIFO_ADDR_WIDTH)
    ) response_fifo (
        .wr_clk(tmu_clk),
        .wr_resetn(tmu_resetn),
        .wr_valid(response_egress_valid),
        .wr_ready(response_fifo_write_ready),
        .wr_data(response_fifo_write_data),
        .rd_clk(gpu_clk),
        .rd_resetn(gpu_resetn),
        .rd_valid(response_fifo_read_valid),
        .rd_ready(1'b1),
        .rd_data(response_fifo_read_data)
    );

    // The dual-clock BRAM read output must not drive fragment DSP inputs
    // directly. This full-rate GPU-side stage consumes one response every
    // clock while providing a local registered source to the raster lane.
    always @(posedge gpu_clk) begin
        if (response_fifo_read_valid)
            response_gpu_data <= response_fifo_read_data;
    end

    always @(posedge gpu_clk) begin
        if (!gpu_resetn || flush) begin
            response_gpu_valid <= 1'b0;
        end else begin
            response_gpu_valid <= response_fifo_read_valid;
        end
    end

    assign rsp_valid = response_gpu_valid;
    assign rsp_error = response_gpu_data[160];
    assign rsp_debug = response_gpu_data[159:128];
    assign rsp_texel0 = response_gpu_data[127:96];
    assign rsp_texel1 = response_gpu_data[95:64];
    assign rsp_texel2 = response_gpu_data[63:32];
    assign rsp_texel3 = response_gpu_data[31:0];

    // Terminate cache-FSM request control at a small local registered queue.
    // The Fury cache is blocking, but this two-entry boundary keeps its
    // memory_state decode away from the distant async-FIFO BRAM write enable
    // while retaining full-rate replacement if requests ever become adjacent.
    (* DONT_TOUCH = "TRUE" *) mygpu_elastic_fifo2 #(
        .WIDTH(TEXTURE_ADDR_WIDTH),
        .READY_REPLICA(1)
    ) mem_request_enqueue_stage (
        .clk(tmu_clk),
        .resetn(cache_request_resetn),
        .s_data(cache_mem_read_addr),
        .s_valid(cache_mem_read_req),
        .s_ready(mem_request_enqueue_ready),
        .s_ready_replica(mem_request_enqueue_ready_replica_unused),
        .m_data(mem_request_enqueue_data),
        .m_valid(mem_request_enqueue_valid),
        .m_ready(mem_request_fifo_write_ready)
    );

    assign cache_mem_read_grant = mem_request_enqueue_ready;

    mygpu_async_fifo #(
        .WIDTH(TEXTURE_ADDR_WIDTH),
        .ADDR_WIDTH(MEM_REQUEST_FIFO_ADDR_WIDTH)
    ) mem_request_fifo (
        .wr_clk(tmu_clk),
        .wr_resetn(tmu_resetn),
        .wr_valid(mem_request_enqueue_valid),
        .wr_ready(mem_request_fifo_write_ready),
        .wr_data(mem_request_enqueue_data),
        .rd_clk(gpu_clk),
        .rd_resetn(gpu_resetn),
        .rd_valid(mem_request_fifo_valid),
        .rd_ready(mem_request_fifo_ready),
        .rd_data(mem_request_fifo_data)
    );

    assign mem_request_stage_ready = !mem_request_stage_valid_q ||
        mem_read_grant;
    assign mem_request_fifo_ready = mem_request_stage_ready;
    assign mem_request_stage_data = mem_request_stage_data_q;
    assign mem_request_stage_valid = mem_request_stage_valid_q;
    assign mem_read_req = mem_request_stage_valid_q;
    assign mem_read_addr = {{(ADDR_WIDTH-TEXTURE_ADDR_WIDTH){1'b0}},
                            mem_request_stage_data_q};

    // The asynchronous FIFO already provides storage for queued requests, so
    // this boundary only needs one replaceable output register. A direct
    // capture removes the LUT between the BRAM output and payload register;
    // the registered read arbiter prevents READY from forming a feedback path
    // through lane selection.
    always @(posedge gpu_clk) begin
        if (!gpu_resetn) begin
            mem_request_stage_valid_q <= 1'b0;
        end else if (mem_request_stage_ready) begin
            mem_request_stage_valid_q <= mem_request_fifo_valid;
            if (mem_request_fifo_valid)
                mem_request_stage_data_q <= mem_request_fifo_data;
        end
    end

    mygpu_async_fifo #(
        .WIDTH(MEM_RESPONSE_WIDTH),
        .ADDR_WIDTH(MEM_RESPONSE_FIFO_ADDR_WIDTH)
    ) mem_response_fifo (
        .wr_clk(gpu_clk),
        .wr_resetn(gpu_resetn),
        .wr_valid(mem_read_rvalid),
        .wr_ready(mem_read_rready),
        .wr_data({mem_read_rresp, mem_read_rdata}),
        .rd_clk(tmu_clk),
        .rd_resetn(tmu_resetn),
        .rd_valid(mem_response_fifo_valid),
        .rd_ready(mem_response_fifo_ready),
        .rd_data(mem_response_fifo_data)
    );

    // Keep two registered response credits, but write the selected slot
    // directly from the asynchronous FIFO BRAM. A ring pointer moves the
    // output mux to an ordinary register-to-LUT path and removes the BRAM to
    // shift-register select LUT that dominated the placed 480 MHz domain.
    wire mem_response_stage_push = mem_response_fifo_valid &&
        mem_response_stage_ready_q;
    wire mem_response_stage_pop = mem_response_stage_valid &&
        cache_mem_read_rready;
    assign mem_response_fifo_ready = mem_response_stage_ready_q;
    assign mem_response_stage_data = mem_response_stage_read_q ?
        mem_response_stage_data1_q : mem_response_stage_data0_q;
    assign mem_response_stage_valid =
        mem_response_stage_count_q != 2'd0;

    always @(posedge tmu_clk) begin
        if (!tmu_resetn) begin
            mem_response_stage_read_q <= 1'b0;
            mem_response_stage_write_q <= 1'b0;
            mem_response_stage_count_q <= 2'd0;
            mem_response_stage_ready_q <= 1'b1;
        end else begin
            if (mem_response_stage_push) begin
                if (mem_response_stage_write_q)
                    mem_response_stage_data1_q <= mem_response_fifo_data;
                else
                    mem_response_stage_data0_q <= mem_response_fifo_data;
                mem_response_stage_write_q <=
                    ~mem_response_stage_write_q;
            end
            if (mem_response_stage_pop)
                mem_response_stage_read_q <= ~mem_response_stage_read_q;

            case ({mem_response_stage_push, mem_response_stage_pop})
                2'b10: begin
                    mem_response_stage_count_q <=
                        mem_response_stage_count_q + 2'd1;
                    mem_response_stage_ready_q <=
                        mem_response_stage_count_q == 2'd0;
                end
                2'b01: begin
                    mem_response_stage_count_q <=
                        mem_response_stage_count_q - 2'd1;
                    mem_response_stage_ready_q <= 1'b1;
                end
                default: begin end
            endcase
        end
    end

    generate
        if (FURY_PROFILE != 0) begin : fury_profile
            mygpu_fury_texture_unit #(
                .ADDR_WIDTH(TEXTURE_ADDR_WIDTH),
                .DATA_WIDTH(DATA_WIDTH),
                .CACHE_INDEX_WIDTH(CACHE_INDEX_WIDTH)
            ) texture_cache (
                .clk(tmu_clk), .resetn(tmu_resetn), .flush(tmu_flush),
                .descriptor_update(descriptor_update_tmu),
                .texture_base_addr(
                    request_texture_data_base[TEXTURE_ADDR_WIDTH-1:0]),
                .texture_indexed(request_texture_indexed),
                .texture_palette_base_addr(
                    request_texture_resource_base[TEXTURE_ADDR_WIDTH-1:0]),
                .texture_palette_key(active_texture_descriptor[126:112]),
                .texture_width({16'd0, active_texture_descriptor[79:64]}),
                .texture_height({16'd0, active_texture_descriptor[95:80]}),
                .texture_stride_bytes(
                    (({16'd0, active_texture_descriptor[79:64]} + 32'd3)
                     >> 2) << (request_texture_indexed ? 4 : 6)),
                .texture_mip_level_count(active_texture_descriptor[103:96]),
                .texture_min_filter(active_texture_descriptor[106:104]),
                .texture_mag_filter_linear(active_texture_descriptor[107]),
                .texture_wrap_s(active_texture_descriptor[109:108]),
                .texture_wrap_t(active_texture_descriptor[111:110]),
                .req_valid(cache_request_valid), .req_ready(cache_req_ready),
                .req_mask(cache_request_data[259:256]),
                .req_fast_nearest(
                    active_texture_descriptor[106:104] == 3'd0 &&
                    !active_texture_descriptor[107] &&
                    active_texture_descriptor[109:108] == 2'd0 &&
                    active_texture_descriptor[111:110] == 2'd0),
                .req_u0(cache_request_data[255:224]),
                .req_v0(cache_request_data[223:192]),
                .req_u1(cache_request_data[191:160]),
                .req_v1(cache_request_data[159:128]),
                .req_u2(cache_request_data[127:96]),
                .req_v2(cache_request_data[95:64]),
                .req_u3(cache_request_data[63:32]),
                .req_v3(cache_request_data[31:0]),
                .rsp_valid(cache_rsp_valid), .rsp_error(cache_rsp_error),
                .rsp_texel0(cache_rsp_texel0),
                .rsp_texel1(cache_rsp_texel1),
                .rsp_texel2(cache_rsp_texel2),
                .rsp_texel3(cache_rsp_texel3),
                .rsp_debug(cache_rsp_debug),
                .mem_read_req(cache_mem_read_req),
                .mem_read_addr(cache_mem_read_addr),
                .mem_read_grant(cache_mem_read_grant),
                .mem_read_rdata(
                    mem_response_stage_data[DATA_WIDTH-1:0]),
                .mem_read_rresp(
                    mem_response_stage_data[DATA_WIDTH+1:DATA_WIDTH]),
                .mem_read_rvalid(mem_response_stage_valid),
                .mem_read_rready(cache_mem_read_rready),
                .debug_hits(cache_debug_hits),
                .debug_misses(cache_debug_misses),
                .debug_fills(cache_debug_fills),
                .debug_flushes(cache_debug_flushes),
                .debug_mshr_allocations(cache_debug_mshr_allocations),
                .debug_mshr_coalesces(cache_debug_mshr_coalesces),
                .debug_hit_under_miss_cycles(
                    cache_debug_hit_under_miss_cycles),
                .debug_mshr_max_occupancy(
                    cache_debug_mshr_max_occupancy)
            );
        end else begin : generic_profile
            mygpu_texture_cache #(
                .ADDR_WIDTH(TEXTURE_ADDR_WIDTH),
                .DATA_WIDTH(DATA_WIDTH),
                .CACHE_INDEX_WIDTH(CACHE_INDEX_WIDTH),
                .SINGLE_CONTEXT(0)
            ) texture_cache (
        .clk(tmu_clk),
        .resetn(tmu_resetn),
        .flush(tmu_flush),
        .texture_base_addr(
            request_texture_data_base[TEXTURE_ADDR_WIDTH-1:0]),
        .texture_indexed(request_texture_indexed),
        .texture_palette_base_addr(
            request_texture_resource_base[TEXTURE_ADDR_WIDTH-1:0]),
        .texture_palette_key(active_texture_descriptor[126:112]),
        .texture_width({16'd0, active_texture_descriptor[79:64]}),
        .texture_height({16'd0, active_texture_descriptor[95:80]}),
        .texture_stride_bytes(
            (({16'd0, active_texture_descriptor[79:64]} + 32'd3)
             >> 2) << (request_texture_indexed ? 4 : 6)),
        .texture_mip_level_count(active_texture_descriptor[103:96]),
        .texture_min_filter(active_texture_descriptor[106:104]),
        .texture_mag_filter_linear(active_texture_descriptor[107]),
        .texture_wrap_s(active_texture_descriptor[109:108]),
        .texture_wrap_t(active_texture_descriptor[111:110]),
        .req_valid(cache_request_valid),
        .req_ready(cache_req_ready),
        .req_fast_nearest(
            active_texture_descriptor[106:104] == 3'd0 &&
            !active_texture_descriptor[107] &&
            active_texture_descriptor[109:108] == 2'd0 &&
            active_texture_descriptor[111:110] == 2'd0),
        .req_u0(cache_request_data[255:224]),
        .req_v0(cache_request_data[223:192]),
        .req_u1(cache_request_data[191:160]),
        .req_v1(cache_request_data[159:128]),
        .req_u2(cache_request_data[127:96]),
        .req_v2(cache_request_data[95:64]),
        .req_u3(cache_request_data[63:32]),
        .req_v3(cache_request_data[31:0]),
        .rsp_valid(cache_rsp_valid),
        .rsp_error(cache_rsp_error),
        .rsp_texel0(cache_rsp_texel0),
        .rsp_texel1(cache_rsp_texel1),
        .rsp_texel2(cache_rsp_texel2),
        .rsp_texel3(cache_rsp_texel3),
        .rsp_debug(cache_rsp_debug),
        .mem_read_req(cache_mem_read_req),
        .mem_read_addr(cache_mem_read_addr),
        .mem_read_grant(cache_mem_read_grant),
        .mem_read_rdata(mem_response_stage_data[DATA_WIDTH-1:0]),
        .mem_read_rresp(
            mem_response_stage_data[DATA_WIDTH+1:DATA_WIDTH]),
        .mem_read_rvalid(mem_response_stage_valid),
        .mem_read_rready(cache_mem_read_rready),
        .debug_hits(cache_debug_hits),
        .debug_misses(cache_debug_misses),
        .debug_fills(cache_debug_fills),
        .debug_flushes(cache_debug_flushes),
        .debug_mshr_allocations(cache_debug_mshr_allocations),
        .debug_mshr_coalesces(cache_debug_mshr_coalesces),
        .debug_hit_under_miss_cycles(
            cache_debug_hit_under_miss_cycles),
        .debug_mshr_max_occupancy(cache_debug_mshr_max_occupancy)
            );
        end
    endgenerate

endmodule
