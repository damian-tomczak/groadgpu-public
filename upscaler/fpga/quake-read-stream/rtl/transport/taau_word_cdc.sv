// Serialized byte-addressed 64-bit word port across two clock domains.
// One common reset_async invalidates the whole transaction epoch. The caller
// must reset the engine, word-memory adapter and DDR controller coherently;
// neither side may be reset/reused independently while a word is outstanding.
// s_reset/m_reset are locally synchronized releases, not controller feedback.
//
// Uses the existing bounded Gray-pointer FIFO. Physical Gray max-delay/skew,
// synchronizer/held-data and reset recovery checks remain a board obligation.
// reset_async must be the common pre-release epoch request, never a reset
// already released by a different clock domain.
// Functional simulation and ASYNC_REG attributes do not qualify physical CDC.
module taau_word_cdc #(
    parameter integer FIFO_DEPTH = 2
) (
    input wire reset_async, input wire s_clk, input wire m_clk,
    input wire s_req_valid, output wire s_req_ready,
    input wire s_req_write, input wire [31:0] s_req_addr,
    input wire [63:0] s_req_wdata, input wire [7:0] s_req_wstrb,
    output wire s_rsp_valid, input wire s_rsp_ready,
    output wire [63:0] s_rsp_rdata, output wire s_rsp_error,
    output wire m_req_valid, input wire m_req_ready,
    output wire m_req_write, output wire [31:0] m_req_addr,
    output wire [63:0] m_req_wdata, output wire [7:0] m_req_wstrb,
    input wire m_rsp_valid, output wire m_rsp_ready,
    input wire [63:0] m_rsp_rdata, input wire m_rsp_error,
    input wire m_calib_complete, input wire m_memory_fault,
    output wire s_reset, output wire m_reset,
    output wire s_online, output wire m_online,
    output wire s_calib_complete, output wire s_fault, output wire m_fault,
    output wire s_busy, output wire m_busy
);
    (* ASYNC_REG="TRUE", syn_preserve=1 *) reg [1:0] s_reset_pipe=2'b11, m_reset_pipe=2'b11;
    always @(posedge s_clk or posedge reset_async)
        if(reset_async)s_reset_pipe<=2'b11;
        else s_reset_pipe<={s_reset_pipe[0],1'b0};
    always @(posedge m_clk or posedge reset_async)
        if(reset_async)m_reset_pipe<=2'b11;
        else m_reset_pipe<={m_reset_pipe[0],1'b0};
    assign s_reset=s_reset_pipe[1];
    assign m_reset=m_reset_pipe[1];

    wire req_s_online,req_m_online,rsp_m_online,rsp_s_online;
    wire req_q_ready,req_q_valid,rsp_q_ready,rsp_q_valid;
    wire [104:0] req_q_data;
    wire [64:0] rsp_q_data;
    reg s_outstanding,m_outstanding,s_local_fault,m_local_fault,m_calibration_seen;
    (* ASYNC_REG="TRUE", syn_preserve=1 *) reg fault_s1,fault_s2,calib_s1,calib_s2;
    (* syn_preserve=1 *) reg memory_fault_published, memory_calib_published;
    assign s_online=!s_reset && req_s_online && rsp_s_online;
    assign m_online=!m_reset && req_m_online && rsp_m_online;
    assign m_fault=m_local_fault || m_memory_fault;
    assign s_fault=s_local_fault || fault_s2;
    assign s_calib_complete=calib_s2;
    assign s_busy=s_outstanding || s_fault;
    assign m_busy=m_outstanding || req_q_valid || m_fault;

    // The memory endpoint runs at100MHz and the source at50MHz. Publish its
    // status between their coincident rising edges, together with the FIFO
    // payload/pointer publication. Local reset asynchronously clears the
    // publication even while the memory clock is stopped.
    always @(negedge m_clk or posedge m_reset) begin
        if(m_reset)begin memory_fault_published<=0;memory_calib_published<=0;end
        else begin
            memory_fault_published<=m_fault;
            memory_calib_published<=m_calib_complete;
        end
    end
    // A reset held in a stopped memory clock must not import a stale memory
    // fault/calibration status into the next source epoch before peer release.
    always @(posedge s_clk or posedge s_reset)begin
        if(s_reset)begin fault_s1<=0;fault_s2<=0;calib_s1<=0;calib_s2<=0;end
        else begin
            fault_s1<=memory_fault_published;fault_s2<=fault_s1;
            calib_s1<=memory_calib_published;calib_s2<=calib_s1;
        end
    end

    wire source_admission=s_online && s_calib_complete && !s_fault && !s_outstanding;
    assign s_req_ready=source_admission && req_q_ready;
    wire s_request_fire=s_req_valid && s_req_ready;
    assign {m_req_write,m_req_addr,m_req_wdata,m_req_wstrb}=req_q_data;
    assign m_req_valid=m_online && m_calib_complete && !m_fault && !m_outstanding && req_q_valid;
    wire m_request_fire=m_req_valid && m_req_ready;
    // Permit an immediate response only when the request is actually accepted
    // at the same edge. A response without either claim poisons the epoch.
    wire memory_claim=m_outstanding || m_request_fire;
    assign m_rsp_ready=m_online && memory_claim && rsp_q_ready;
    wire m_response_fire=m_rsp_valid && m_rsp_ready;
    assign s_rsp_valid=s_online && s_outstanding && rsp_q_valid;
    assign {s_rsp_error,s_rsp_rdata}=rsp_q_data;
    wire s_response_fire=s_rsp_valid && s_rsp_ready;

    // These private word queues capture only an owned, pointer-published head.
    // The receiver holds its public head through backpressure. Its private raw
    // falling-edge sample may track free slots before an owned publication.
    // The two-entry default is an explicit FF bank; other depths infer storage.
    taau_async_fifo #(.WIDTH(105),.DEPTH(FIFO_DEPTH),.OWNED_HEAD_STAGE(1),
        .DEST_CDC_FALLING_EDGE(1),.SHARED_DOMAIN_RESETS(1),.FF_STORAGE(FIFO_DEPTH==2)) requests (
        .reset_async(reset_async),.s_clk(s_clk),
        .s_valid(s_req_valid && source_admission),.s_ready(req_q_ready),
        .s_data({s_req_write,s_req_addr,s_req_wdata,s_req_wstrb}),.s_online(req_s_online),
        .m_clk(m_clk),.m_valid(req_q_valid),.m_ready(m_request_fire),.m_data(req_q_data),.m_online(req_m_online),
        .s_domain_reset(s_reset),.m_domain_reset(m_reset));
    // Response admission never rewrites an offered result when a fault arrives.
    // The separately synchronized sticky fault invalidates memory independently;
    // a response already held under backpressure keeps its exact data/error.
    // The response producer prefetches only its next unpublished free slot.
    // Accepted enqueue still owns pointer publication and stores the accepted
    // result before the same falling-edge publisher; full slots stay immutable.
    taau_async_fifo #(.WIDTH(65),.DEPTH(FIFO_DEPTH),.OWNED_HEAD_STAGE(1),
        .SOURCE_CDC_FALLING_EDGE(1),.PREFETCH_FREE_SLOT(1),
        .SHARED_DOMAIN_RESETS(1),.FF_STORAGE(FIFO_DEPTH==2)) responses (
        .reset_async(reset_async),.s_clk(m_clk),
        .s_valid(m_rsp_valid && m_online && memory_claim),.s_ready(rsp_q_ready),
        .s_data({m_rsp_error,m_rsp_rdata}),.s_online(rsp_m_online),
        .m_clk(s_clk),.m_valid(rsp_q_valid),.m_ready(s_rsp_ready && s_online && s_outstanding),
        .m_data(rsp_q_data),.m_online(rsp_s_online),.s_domain_reset(m_reset),.m_domain_reset(s_reset));

    always @(posedge s_clk or posedge s_reset)begin
        if(s_reset)begin s_outstanding<=0;s_local_fault<=0;end
        else begin
            if(s_request_fire)s_outstanding<=1;
            if(s_response_fire)s_outstanding<=0;
            if(s_online && rsp_q_valid && !s_outstanding)s_local_fault<=1;
        end
    end
    always @(posedge m_clk or posedge m_reset)begin
        if(m_reset)begin m_outstanding<=0;m_local_fault<=0;m_calibration_seen<=0;end
        else begin
            if(m_calib_complete)m_calibration_seen<=1;
            if(m_memory_fault || (m_calibration_seen && !m_calib_complete))m_local_fault<=1;
            if(m_online && m_rsp_valid && !memory_claim)m_local_fault<=1;
            if(m_request_fire)m_outstanding<=1;
            if(m_response_fire)m_outstanding<=0;
        end
    end
endmodule
