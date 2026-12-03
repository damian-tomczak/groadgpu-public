`timescale 1ns / 1ps

module mygpu_texture_l2_cache #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer BANK_INDEX_WIDTH = 9
) (
    input wire clk,
    input wire resetn,
    input wire flush,

    input wire lane0_req,
    input wire [ADDR_WIDTH-1:0] lane0_addr,
    output wire lane0_grant,
    output wire [DATA_WIDTH-1:0] lane0_rdata,
    output wire [1:0] lane0_rresp,
    output wire lane0_rvalid,
    input wire lane0_rready,

    input wire lane1_req,
    input wire [ADDR_WIDTH-1:0] lane1_addr,
    output wire lane1_grant,
    output wire [DATA_WIDTH-1:0] lane1_rdata,
    output wire [1:0] lane1_rresp,
    output wire lane1_rvalid,
    input wire lane1_rready,

    input wire lane2_req,
    input wire [ADDR_WIDTH-1:0] lane2_addr,
    output wire lane2_grant,
    output wire [DATA_WIDTH-1:0] lane2_rdata,
    output wire [1:0] lane2_rresp,
    output wire lane2_rvalid,
    input wire lane2_rready,

    input wire lane3_req,
    input wire [ADDR_WIDTH-1:0] lane3_addr,
    output wire lane3_grant,
    output wire [DATA_WIDTH-1:0] lane3_rdata,
    output wire [1:0] lane3_rresp,
    output wire lane3_rvalid,
    input wire lane3_rready,

    output reg mem_read_req,
    output reg [ADDR_WIDTH-1:0] mem_read_addr,
    output reg [2:0] mem_read_id,
    input wire mem_read_grant,
    input wire [2:0] mem_read_grant_id,
    input wire [2:0] mem_read_response_id,
    input wire [DATA_WIDTH-1:0] mem_read_rdata,
    input wire [1:0] mem_read_rresp,
    input wire mem_read_rlast,
    input wire mem_read_rvalid,
    output wire mem_read_rready,

    output wire busy,
    output reg [31:0] debug_hits,
    output reg [31:0] debug_misses,
    output reg [31:0] debug_fills,
    output reg [31:0] debug_flushes,
    output reg [31:0] debug_mem_reads,
    output reg [31:0] debug_bank_stalls,
    output reg [31:0] debug_max_outstanding,
    output reg [31:0] debug_parallel_cycles
);

    wire [3:0] lane0_bank_mask = 4'b0001 << lane0_addr[5:4];
    wire [3:0] lane1_bank_mask = 4'b0001 << lane1_addr[5:4];
    wire [3:0] lane2_bank_mask = 4'b0001 << lane2_addr[5:4];
    wire [3:0] lane3_bank_mask = 4'b0001 << lane3_addr[5:4];

    wire [3:0] bank0_lane_mask = {
        lane3_req && lane3_bank_mask[0],
        lane2_req && lane2_bank_mask[0],
        lane1_req && lane1_bank_mask[0],
        lane0_req && lane0_bank_mask[0]
    };
    wire [3:0] bank1_lane_mask = {
        lane3_req && lane3_bank_mask[1],
        lane2_req && lane2_bank_mask[1],
        lane1_req && lane1_bank_mask[1],
        lane0_req && lane0_bank_mask[1]
    };
    wire [3:0] bank2_lane_mask = {
        lane3_req && lane3_bank_mask[2],
        lane2_req && lane2_bank_mask[2],
        lane1_req && lane1_bank_mask[2],
        lane0_req && lane0_bank_mask[2]
    };
    wire [3:0] bank3_lane_mask = {
        lane3_req && lane3_bank_mask[3],
        lane2_req && lane2_bank_mask[3],
        lane1_req && lane1_bank_mask[3],
        lane0_req && lane0_bank_mask[3]
    };

    reg [1:0] bank0_request_rr;
    reg [1:0] bank1_request_rr;
    reg [1:0] bank2_request_rr;
    reg [1:0] bank3_request_rr;
    reg [1:0] mem_request_rr;

    function [2:0] pick_round_robin;
        input [3:0] request_mask;
        input [1:0] start_lane;
        begin
            pick_round_robin = {1'b0, start_lane};
            case (start_lane)
                2'd0: begin
                    if (request_mask[0]) pick_round_robin = 3'b100;
                    else if (request_mask[1]) pick_round_robin = 3'b101;
                    else if (request_mask[2]) pick_round_robin = 3'b110;
                    else if (request_mask[3]) pick_round_robin = 3'b111;
                end
                2'd1: begin
                    if (request_mask[1]) pick_round_robin = 3'b101;
                    else if (request_mask[2]) pick_round_robin = 3'b110;
                    else if (request_mask[3]) pick_round_robin = 3'b111;
                    else if (request_mask[0]) pick_round_robin = 3'b100;
                end
                2'd2: begin
                    if (request_mask[2]) pick_round_robin = 3'b110;
                    else if (request_mask[3]) pick_round_robin = 3'b111;
                    else if (request_mask[0]) pick_round_robin = 3'b100;
                    else if (request_mask[1]) pick_round_robin = 3'b101;
                end
                default: begin
                    if (request_mask[3]) pick_round_robin = 3'b111;
                    else if (request_mask[0]) pick_round_robin = 3'b100;
                    else if (request_mask[1]) pick_round_robin = 3'b101;
                    else if (request_mask[2]) pick_round_robin = 3'b110;
                end
            endcase
        end
    endfunction

    wire [2:0] bank0_pick = pick_round_robin(
        bank0_lane_mask, bank0_request_rr);
    wire [2:0] bank1_pick = pick_round_robin(
        bank1_lane_mask, bank1_request_rr);
    wire [2:0] bank2_pick = pick_round_robin(
        bank2_lane_mask, bank2_request_rr);
    wire [2:0] bank3_pick = pick_round_robin(
        bank3_lane_mask, bank3_request_rr);
    wire [ADDR_WIDTH-1:0] bank0_req_addr =
        bank0_pick[1:0] == 2'd0 ? lane0_addr :
        bank0_pick[1:0] == 2'd1 ? lane1_addr :
        bank0_pick[1:0] == 2'd2 ? lane2_addr : lane3_addr;
    wire [ADDR_WIDTH-1:0] bank1_req_addr =
        bank1_pick[1:0] == 2'd0 ? lane0_addr :
        bank1_pick[1:0] == 2'd1 ? lane1_addr :
        bank1_pick[1:0] == 2'd2 ? lane2_addr : lane3_addr;
    wire [ADDR_WIDTH-1:0] bank2_req_addr =
        bank2_pick[1:0] == 2'd0 ? lane0_addr :
        bank2_pick[1:0] == 2'd1 ? lane1_addr :
        bank2_pick[1:0] == 2'd2 ? lane2_addr : lane3_addr;
    wire [ADDR_WIDTH-1:0] bank3_req_addr =
        bank3_pick[1:0] == 2'd0 ? lane0_addr :
        bank3_pick[1:0] == 2'd1 ? lane1_addr :
        bank3_pick[1:0] == 2'd2 ? lane2_addr : lane3_addr;

    wire bank0_req_grant;
    wire bank1_req_grant;
    wire bank2_req_grant;
    wire bank3_req_grant;

    wire bank0_mem_req;
    wire bank1_mem_req;
    wire bank2_mem_req;
    wire bank3_mem_req;
    wire [ADDR_WIDTH-1:0] bank0_mem_addr;
    wire [ADDR_WIDTH-1:0] bank1_mem_addr;
    wire [ADDR_WIDTH-1:0] bank2_mem_addr;
    wire [ADDR_WIDTH-1:0] bank3_mem_addr;
    wire bank0_mem_slot;
    wire bank1_mem_slot;
    wire bank2_mem_slot;
    wire bank3_mem_slot;
    wire bank0_mem_rready;
    wire bank1_mem_rready;
    wire bank2_mem_rready;
    wire bank3_mem_rready;

    wire [1:0] bank0_rsp_lane;
    wire [1:0] bank1_rsp_lane;
    wire [1:0] bank2_rsp_lane;
    wire [1:0] bank3_rsp_lane;
    wire [DATA_WIDTH-1:0] bank0_rsp_data;
    wire [DATA_WIDTH-1:0] bank1_rsp_data;
    wire [DATA_WIDTH-1:0] bank2_rsp_data;
    wire [DATA_WIDTH-1:0] bank3_rsp_data;
    wire [1:0] bank0_rsp_resp;
    wire [1:0] bank1_rsp_resp;
    wire [1:0] bank2_rsp_resp;
    wire [1:0] bank3_rsp_resp;
    wire bank0_rsp_valid;
    wire bank1_rsp_valid;
    wire bank2_rsp_valid;
    wire bank3_rsp_valid;
    wire bank0_rsp_ready =
        bank0_rsp_lane == 2'd0 ? lane0_rready :
        bank0_rsp_lane == 2'd1 ? lane1_rready :
        bank0_rsp_lane == 2'd2 ? lane2_rready : lane3_rready;
    wire bank1_rsp_ready =
        bank1_rsp_lane == 2'd0 ? lane0_rready :
        bank1_rsp_lane == 2'd1 ? lane1_rready :
        bank1_rsp_lane == 2'd2 ? lane2_rready : lane3_rready;
    wire bank2_rsp_ready =
        bank2_rsp_lane == 2'd0 ? lane0_rready :
        bank2_rsp_lane == 2'd1 ? lane1_rready :
        bank2_rsp_lane == 2'd2 ? lane2_rready : lane3_rready;
    wire bank3_rsp_ready =
        bank3_rsp_lane == 2'd0 ? lane0_rready :
        bank3_rsp_lane == 2'd1 ? lane1_rready :
        bank3_rsp_lane == 2'd2 ? lane2_rready : lane3_rready;

    wire bank0_busy;
    wire bank1_busy;
    wire bank2_busy;
    wire bank3_busy;
    wire [1:0] bank0_read_outstanding;
    wire [1:0] bank1_read_outstanding;
    wire [1:0] bank2_read_outstanding;
    wire [1:0] bank3_read_outstanding;
    wire bank0_hit_event;
    wire bank1_hit_event;
    wire bank2_hit_event;
    wire bank3_hit_event;
    wire bank0_miss_event;
    wire bank1_miss_event;
    wire bank2_miss_event;
    wire bank3_miss_event;
    wire bank0_fill_event;
    wire bank1_fill_event;
    wire bank2_fill_event;
    wire bank3_fill_event;

    wire bank0_mem_grant = mem_read_grant &&
        mem_read_grant_id[2:1] == 2'd0;
    wire bank1_mem_grant = mem_read_grant &&
        mem_read_grant_id[2:1] == 2'd1;
    wire bank2_mem_grant = mem_read_grant &&
        mem_read_grant_id[2:1] == 2'd2;
    wire bank3_mem_grant = mem_read_grant &&
        mem_read_grant_id[2:1] == 2'd3;

    wire bank0_mem_rvalid = mem_read_rvalid &&
        mem_read_response_id[2:1] == 2'd0;
    wire bank1_mem_rvalid = mem_read_rvalid &&
        mem_read_response_id[2:1] == 2'd1;
    wire bank2_mem_rvalid = mem_read_rvalid &&
        mem_read_response_id[2:1] == 2'd2;
    wire bank3_mem_rvalid = mem_read_rvalid &&
        mem_read_response_id[2:1] == 2'd3;

    mygpu_texture_l2_bank #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .BANK_INDEX_WIDTH(BANK_INDEX_WIDTH)
    ) bank0 (
        .clk(clk), .resetn(resetn), .flush(flush),
        .req_valid(bank0_pick[2]),
        .req_addr(bank0_req_addr),
        .req_lane(bank0_pick[1:0]), .req_grant(bank0_req_grant),
        .rsp_lane(bank0_rsp_lane), .rsp_data(bank0_rsp_data),
        .rsp_resp(bank0_rsp_resp), .rsp_valid(bank0_rsp_valid),
        .rsp_ready(bank0_rsp_ready),
        .mem_read_req(bank0_mem_req), .mem_read_addr(bank0_mem_addr),
        .mem_read_slot(bank0_mem_slot),
        .mem_read_grant(bank0_mem_grant),
        .mem_read_grant_slot(mem_read_grant_id[0]),
        .mem_read_response_slot(mem_read_response_id[0]),
        .mem_read_rdata(mem_read_rdata), .mem_read_rresp(mem_read_rresp),
        .mem_read_rlast(mem_read_rlast),
        .mem_read_rvalid(bank0_mem_rvalid),
        .mem_read_rready(bank0_mem_rready),
        .busy(bank0_busy), .read_outstanding(bank0_read_outstanding),
        .hit_event(bank0_hit_event), .miss_event(bank0_miss_event),
        .fill_event(bank0_fill_event)
    );

    mygpu_texture_l2_bank #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .BANK_INDEX_WIDTH(BANK_INDEX_WIDTH)
    ) bank1 (
        .clk(clk), .resetn(resetn), .flush(flush),
        .req_valid(bank1_pick[2]),
        .req_addr(bank1_req_addr),
        .req_lane(bank1_pick[1:0]), .req_grant(bank1_req_grant),
        .rsp_lane(bank1_rsp_lane), .rsp_data(bank1_rsp_data),
        .rsp_resp(bank1_rsp_resp), .rsp_valid(bank1_rsp_valid),
        .rsp_ready(bank1_rsp_ready),
        .mem_read_req(bank1_mem_req), .mem_read_addr(bank1_mem_addr),
        .mem_read_slot(bank1_mem_slot),
        .mem_read_grant(bank1_mem_grant),
        .mem_read_grant_slot(mem_read_grant_id[0]),
        .mem_read_response_slot(mem_read_response_id[0]),
        .mem_read_rdata(mem_read_rdata), .mem_read_rresp(mem_read_rresp),
        .mem_read_rlast(mem_read_rlast),
        .mem_read_rvalid(bank1_mem_rvalid),
        .mem_read_rready(bank1_mem_rready),
        .busy(bank1_busy), .read_outstanding(bank1_read_outstanding),
        .hit_event(bank1_hit_event), .miss_event(bank1_miss_event),
        .fill_event(bank1_fill_event)
    );

    mygpu_texture_l2_bank #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .BANK_INDEX_WIDTH(BANK_INDEX_WIDTH)
    ) bank2 (
        .clk(clk), .resetn(resetn), .flush(flush),
        .req_valid(bank2_pick[2]),
        .req_addr(bank2_req_addr),
        .req_lane(bank2_pick[1:0]), .req_grant(bank2_req_grant),
        .rsp_lane(bank2_rsp_lane), .rsp_data(bank2_rsp_data),
        .rsp_resp(bank2_rsp_resp), .rsp_valid(bank2_rsp_valid),
        .rsp_ready(bank2_rsp_ready),
        .mem_read_req(bank2_mem_req), .mem_read_addr(bank2_mem_addr),
        .mem_read_slot(bank2_mem_slot),
        .mem_read_grant(bank2_mem_grant),
        .mem_read_grant_slot(mem_read_grant_id[0]),
        .mem_read_response_slot(mem_read_response_id[0]),
        .mem_read_rdata(mem_read_rdata), .mem_read_rresp(mem_read_rresp),
        .mem_read_rlast(mem_read_rlast),
        .mem_read_rvalid(bank2_mem_rvalid),
        .mem_read_rready(bank2_mem_rready),
        .busy(bank2_busy), .read_outstanding(bank2_read_outstanding),
        .hit_event(bank2_hit_event), .miss_event(bank2_miss_event),
        .fill_event(bank2_fill_event)
    );

    mygpu_texture_l2_bank #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .BANK_INDEX_WIDTH(BANK_INDEX_WIDTH)
    ) bank3 (
        .clk(clk), .resetn(resetn), .flush(flush),
        .req_valid(bank3_pick[2]),
        .req_addr(bank3_req_addr),
        .req_lane(bank3_pick[1:0]), .req_grant(bank3_req_grant),
        .rsp_lane(bank3_rsp_lane), .rsp_data(bank3_rsp_data),
        .rsp_resp(bank3_rsp_resp), .rsp_valid(bank3_rsp_valid),
        .rsp_ready(bank3_rsp_ready),
        .mem_read_req(bank3_mem_req), .mem_read_addr(bank3_mem_addr),
        .mem_read_slot(bank3_mem_slot),
        .mem_read_grant(bank3_mem_grant),
        .mem_read_grant_slot(mem_read_grant_id[0]),
        .mem_read_response_slot(mem_read_response_id[0]),
        .mem_read_rdata(mem_read_rdata), .mem_read_rresp(mem_read_rresp),
        .mem_read_rlast(mem_read_rlast),
        .mem_read_rvalid(bank3_mem_rvalid),
        .mem_read_rready(bank3_mem_rready),
        .busy(bank3_busy), .read_outstanding(bank3_read_outstanding),
        .hit_event(bank3_hit_event), .miss_event(bank3_miss_event),
        .fill_event(bank3_fill_event)
    );

    assign lane0_grant =
        (bank0_req_grant && bank0_pick[1:0] == 2'd0) ||
        (bank1_req_grant && bank1_pick[1:0] == 2'd0) ||
        (bank2_req_grant && bank2_pick[1:0] == 2'd0) ||
        (bank3_req_grant && bank3_pick[1:0] == 2'd0);
    assign lane1_grant =
        (bank0_req_grant && bank0_pick[1:0] == 2'd1) ||
        (bank1_req_grant && bank1_pick[1:0] == 2'd1) ||
        (bank2_req_grant && bank2_pick[1:0] == 2'd1) ||
        (bank3_req_grant && bank3_pick[1:0] == 2'd1);
    assign lane2_grant =
        (bank0_req_grant && bank0_pick[1:0] == 2'd2) ||
        (bank1_req_grant && bank1_pick[1:0] == 2'd2) ||
        (bank2_req_grant && bank2_pick[1:0] == 2'd2) ||
        (bank3_req_grant && bank3_pick[1:0] == 2'd2);
    assign lane3_grant =
        (bank0_req_grant && bank0_pick[1:0] == 2'd3) ||
        (bank1_req_grant && bank1_pick[1:0] == 2'd3) ||
        (bank2_req_grant && bank2_pick[1:0] == 2'd3) ||
        (bank3_req_grant && bank3_pick[1:0] == 2'd3);

    wire bank0_to_lane0 = bank0_rsp_valid && bank0_rsp_lane == 2'd0;
    wire bank1_to_lane0 = bank1_rsp_valid && bank1_rsp_lane == 2'd0;
    wire bank2_to_lane0 = bank2_rsp_valid && bank2_rsp_lane == 2'd0;
    wire bank3_to_lane0 = bank3_rsp_valid && bank3_rsp_lane == 2'd0;
    wire bank0_to_lane1 = bank0_rsp_valid && bank0_rsp_lane == 2'd1;
    wire bank1_to_lane1 = bank1_rsp_valid && bank1_rsp_lane == 2'd1;
    wire bank2_to_lane1 = bank2_rsp_valid && bank2_rsp_lane == 2'd1;
    wire bank3_to_lane1 = bank3_rsp_valid && bank3_rsp_lane == 2'd1;
    wire bank0_to_lane2 = bank0_rsp_valid && bank0_rsp_lane == 2'd2;
    wire bank1_to_lane2 = bank1_rsp_valid && bank1_rsp_lane == 2'd2;
    wire bank2_to_lane2 = bank2_rsp_valid && bank2_rsp_lane == 2'd2;
    wire bank3_to_lane2 = bank3_rsp_valid && bank3_rsp_lane == 2'd2;
    wire bank0_to_lane3 = bank0_rsp_valid && bank0_rsp_lane == 2'd3;
    wire bank1_to_lane3 = bank1_rsp_valid && bank1_rsp_lane == 2'd3;
    wire bank2_to_lane3 = bank2_rsp_valid && bank2_rsp_lane == 2'd3;
    wire bank3_to_lane3 = bank3_rsp_valid && bank3_rsp_lane == 2'd3;

    assign lane0_rvalid = bank0_to_lane0 || bank1_to_lane0 ||
        bank2_to_lane0 || bank3_to_lane0;
    assign lane1_rvalid = bank0_to_lane1 || bank1_to_lane1 ||
        bank2_to_lane1 || bank3_to_lane1;
    assign lane2_rvalid = bank0_to_lane2 || bank1_to_lane2 ||
        bank2_to_lane2 || bank3_to_lane2;
    assign lane3_rvalid = bank0_to_lane3 || bank1_to_lane3 ||
        bank2_to_lane3 || bank3_to_lane3;

    assign lane0_rdata = bank0_to_lane0 ? bank0_rsp_data :
        bank1_to_lane0 ? bank1_rsp_data :
        bank2_to_lane0 ? bank2_rsp_data : bank3_rsp_data;
    assign lane1_rdata = bank0_to_lane1 ? bank0_rsp_data :
        bank1_to_lane1 ? bank1_rsp_data :
        bank2_to_lane1 ? bank2_rsp_data : bank3_rsp_data;
    assign lane2_rdata = bank0_to_lane2 ? bank0_rsp_data :
        bank1_to_lane2 ? bank1_rsp_data :
        bank2_to_lane2 ? bank2_rsp_data : bank3_rsp_data;
    assign lane3_rdata = bank0_to_lane3 ? bank0_rsp_data :
        bank1_to_lane3 ? bank1_rsp_data :
        bank2_to_lane3 ? bank2_rsp_data : bank3_rsp_data;

    assign lane0_rresp = bank0_to_lane0 ? bank0_rsp_resp :
        bank1_to_lane0 ? bank1_rsp_resp :
        bank2_to_lane0 ? bank2_rsp_resp : bank3_rsp_resp;
    assign lane1_rresp = bank0_to_lane1 ? bank0_rsp_resp :
        bank1_to_lane1 ? bank1_rsp_resp :
        bank2_to_lane1 ? bank2_rsp_resp : bank3_rsp_resp;
    assign lane2_rresp = bank0_to_lane2 ? bank0_rsp_resp :
        bank1_to_lane2 ? bank1_rsp_resp :
        bank2_to_lane2 ? bank2_rsp_resp : bank3_rsp_resp;
    assign lane3_rresp = bank0_to_lane3 ? bank0_rsp_resp :
        bank1_to_lane3 ? bank1_rsp_resp :
        bank2_to_lane3 ? bank2_rsp_resp : bank3_rsp_resp;

    wire [3:0] bank_mem_request_mask = {
        bank3_mem_req, bank2_mem_req, bank1_mem_req, bank0_mem_req};
    wire [2:0] mem_pick = pick_round_robin(
        bank_mem_request_mask, mem_request_rr);
    wire [3:0] mem_refill_mask = bank_mem_request_mask &
        ~(4'b0001 << mem_read_id[2:1]);
    wire [2:0] mem_refill_pick = pick_round_robin(
        mem_refill_mask, mem_read_id[2:1] + 2'd1);
    wire mem_slot_refill = mem_read_req && mem_read_grant &&
        mem_refill_pick[2];
    wire [2:0] mem_slot_pick = mem_slot_refill ?
        mem_refill_pick : mem_pick;
    wire mem_slot_load = (!mem_read_req && mem_pick[2]) ||
        mem_slot_refill;

    // Register the selected L2 miss before the shared DDR path. The command
    // stays stable under backpressure while a grant can refill the slot from
    // another bank without introducing a bubble between accepted requests.
    always @(posedge clk) begin
        if (mem_slot_load) begin
            case (mem_slot_pick[1:0])
                2'd0: begin
                    mem_read_addr <= bank0_mem_addr;
                    mem_read_id <= {2'd0, bank0_mem_slot};
                end
                2'd1: begin
                    mem_read_addr <= bank1_mem_addr;
                    mem_read_id <= {2'd1, bank1_mem_slot};
                end
                2'd2: begin
                    mem_read_addr <= bank2_mem_addr;
                    mem_read_id <= {2'd2, bank2_mem_slot};
                end
                default: begin
                    mem_read_addr <= bank3_mem_addr;
                    mem_read_id <= {2'd3, bank3_mem_slot};
                end
            endcase
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            mem_read_req <= 1'b0;
        end else if (flush) begin
            mem_read_req <= 1'b0;
        end else if (mem_read_req) begin
            if (mem_read_grant)
                mem_read_req <= mem_refill_pick[2];
        end else if (mem_pick[2]) begin
            mem_read_req <= 1'b1;
        end
    end

    assign mem_read_rready =
        mem_read_response_id[2:1] == 2'd0 ? bank0_mem_rready :
        mem_read_response_id[2:1] == 2'd1 ? bank1_mem_rready :
        mem_read_response_id[2:1] == 2'd2 ? bank2_mem_rready :
        bank3_mem_rready;

    assign busy = bank0_busy || bank1_busy || bank2_busy || bank3_busy;

    wire [2:0] hit_events = {2'd0, bank0_hit_event} +
        {2'd0, bank1_hit_event} + {2'd0, bank2_hit_event} +
        {2'd0, bank3_hit_event};
    wire [2:0] miss_events = {2'd0, bank0_miss_event} +
        {2'd0, bank1_miss_event} + {2'd0, bank2_miss_event} +
        {2'd0, bank3_miss_event};
    wire [2:0] fill_events = {2'd0, bank0_fill_event} +
        {2'd0, bank1_fill_event} + {2'd0, bank2_fill_event} +
        {2'd0, bank3_fill_event};
    wire [2:0] bank_stall_events = {2'd0, lane0_req && !lane0_grant} +
        {2'd0, lane1_req && !lane1_grant} +
        {2'd0, lane2_req && !lane2_grant} +
        {2'd0, lane3_req && !lane3_grant};
    wire [3:0] outstanding_misses =
        {2'd0, bank0_read_outstanding} +
        {2'd0, bank1_read_outstanding} +
        {2'd0, bank2_read_outstanding} +
        {2'd0, bank3_read_outstanding};

    always @(posedge clk) begin
        if (!resetn) begin
            bank0_request_rr <= 2'd0;
            bank1_request_rr <= 2'd1;
            bank2_request_rr <= 2'd2;
            bank3_request_rr <= 2'd3;
            mem_request_rr <= 2'd0;
            debug_hits <= 32'd0;
            debug_misses <= 32'd0;
            debug_fills <= 32'd0;
            debug_flushes <= 32'd0;
            debug_mem_reads <= 32'd0;
            debug_bank_stalls <= 32'd0;
            debug_max_outstanding <= 32'd0;
            debug_parallel_cycles <= 32'd0;
        end else begin
            if (bank0_req_grant)
                bank0_request_rr <= bank0_pick[1:0] + 2'd1;
            if (bank1_req_grant)
                bank1_request_rr <= bank1_pick[1:0] + 2'd1;
            if (bank2_req_grant)
                bank2_request_rr <= bank2_pick[1:0] + 2'd1;
            if (bank3_req_grant)
                bank3_request_rr <= bank3_pick[1:0] + 2'd1;
            if (mem_read_grant)
                mem_request_rr <= mem_read_grant_id[2:1] + 2'd1;

            debug_hits <= debug_hits + {{29{1'b0}}, hit_events};
            debug_misses <= debug_misses + {{29{1'b0}}, miss_events};
            debug_fills <= debug_fills + {{29{1'b0}}, fill_events};
            debug_bank_stalls <= debug_bank_stalls +
                {{29{1'b0}}, bank_stall_events};
            if (flush)
                debug_flushes <= debug_flushes + 32'd1;
            if (mem_read_grant)
                debug_mem_reads <= debug_mem_reads + 32'd1;
            if (outstanding_misses > debug_max_outstanding[3:0])
                debug_max_outstanding <= {{28{1'b0}}, outstanding_misses};
            if (outstanding_misses > 4'd1)
                debug_parallel_cycles <= debug_parallel_cycles + 32'd1;
        end
    end

endmodule

module mygpu_texture_l2_bank #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer BANK_INDEX_WIDTH = 9
) (
    input wire clk,
    input wire resetn,
    input wire flush,
    input wire req_valid,
    input wire [ADDR_WIDTH-1:0] req_addr,
    input wire [1:0] req_lane,
    output wire req_grant,
    output wire [1:0] rsp_lane,
    output wire [DATA_WIDTH-1:0] rsp_data,
    output wire [1:0] rsp_resp,
    output wire rsp_valid,
    input wire rsp_ready,
    output wire mem_read_req,
    output wire [ADDR_WIDTH-1:0] mem_read_addr,
    output wire mem_read_slot,
    input wire mem_read_grant,
    input wire mem_read_grant_slot,
    input wire mem_read_response_slot,
    input wire [DATA_WIDTH-1:0] mem_read_rdata,
    input wire [1:0] mem_read_rresp,
    input wire mem_read_rlast,
    input wire mem_read_rvalid,
    output wire mem_read_rready,
    output wire busy,
    output wire [1:0] read_outstanding,
    output reg hit_event,
    output reg miss_event,
    output reg fill_event
);

    localparam integer BANK_LINES = 1 << BANK_INDEX_WIDTH;
    localparam integer LINE_BEATS = 1;
    localparam integer LINE_BITS = DATA_WIDTH * LINE_BEATS;
    localparam integer LINE_OFFSET_BITS = 4;
    localparam integer BANK_BITS = 2;
    localparam integer TAG_LSB =
        LINE_OFFSET_BITS + BANK_BITS + BANK_INDEX_WIDTH;
    localparam integer TAG_WIDTH = ADDR_WIDTH - TAG_LSB;
    localparam integer QUEUE_DEPTH = 4;
    localparam integer GENERATION_WIDTH = 32;
    localparam [BANK_INDEX_WIDTH-1:0] CACHE_LAST_INDEX =
        BANK_LINES - 1;
    localparam [GENERATION_WIDTH-1:0] GENERATION_LAST =
        {GENERATION_WIDTH{1'b1}};
    localparam [1:0] AXI_RESP_OKAY = 2'b00;

    localparam [1:0] LOOKUP_IDLE = 2'd0;
    localparam [1:0] LOOKUP_READ = 2'd1;
    localparam [1:0] LOOKUP_CHECK = 2'd2;
    localparam [1:0] LOOKUP_DECIDE = 2'd3;

    reg [1:0] lookup_state;
    reg [1:0] queue_head;
    reg [1:0] queue_tail;
    reg [2:0] queue_count;
    reg [ADDR_WIDTH-1:0] queue_addr [0:QUEUE_DEPTH-1];
    reg [1:0] queue_lane [0:QUEUE_DEPTH-1];

    reg [1:0] lookup_lane;
    reg [ADDR_WIDTH-1:0] lookup_addr;
    reg [BANK_INDEX_WIDTH-1:0] lookup_index;
    reg [TAG_WIDTH-1:0] lookup_tag;
    reg [LINE_BITS-1:0] cache_read_data;
    reg [TAG_WIDTH-1:0] cache_read_tag;
    reg [GENERATION_WIDTH-1:0] cache_read_generation;
    reg lookup_hit_q;
    reg [GENERATION_WIDTH-1:0] cache_generation_current;
    reg cache_init_active;
    reg [BANK_INDEX_WIDTH-1:0] cache_init_index;

    reg [1:0] mshr_valid;
    reg [1:0] mshr_issued;
    reg [1:0] mshr_complete;
    reg [1:0] mshr_error;
    reg [ADDR_WIDTH-1:0] mshr_line_addr [0:1];
    reg [BANK_INDEX_WIDTH-1:0] mshr_index [0:1];
    reg [TAG_WIDTH-1:0] mshr_tag [0:1];
    reg [3:0] mshr_waiters [0:1];
    reg [1:0] mshr_fill_beat [0:1];
    reg [LINE_BITS-1:0] mshr_fill_data [0:1];
    reg [1:0] mshr_error_resp [0:1];

    reg response_active;
    reg [1:0] response_lane;
    reg [LINE_BITS-1:0] response_data;
    reg [1:0] response_beat;
    reg [1:0] response_resp;
    reg fill_commit_valid;
    reg [BANK_INDEX_WIDTH-1:0] fill_commit_index;
    reg [TAG_WIDTH-1:0] fill_commit_tag;
    reg [LINE_BITS-1:0] fill_commit_data;

    (* ram_style = "block" *) reg [LINE_BITS-1:0]
        cache_data [0:BANK_LINES-1];
    (* ram_style = "block" *) reg [TAG_WIDTH-1:0]
        cache_tag [0:BANK_LINES-1];
    (* ram_style = "block" *) reg [GENERATION_WIDTH-1:0]
        cache_generation [0:BANK_LINES-1];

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

    function [LINE_BITS-1:0] insert_fill_beat;
        input [LINE_BITS-1:0] line_data;
        input [1:0] beat;
        input [DATA_WIDTH-1:0] beat_data;
        begin
            insert_fill_beat = beat_data;
        end
    endfunction

    wire queue_push = req_valid && queue_count < QUEUE_DEPTH && !flush &&
        !cache_init_active;
    wire queue_pop =
        lookup_state == LOOKUP_IDLE && queue_count != 0 && !flush &&
        !cache_init_active;
    wire [ADDR_WIDTH-1:0] lookup_line_addr =
        {lookup_addr[ADDR_WIDTH-1:LINE_OFFSET_BITS],
         {LINE_OFFSET_BITS{1'b0}}};
    wire lookup_hit =
        cache_read_generation == cache_generation_current &&
        cache_read_tag == lookup_tag;
    wire mshr0_match = mshr_valid[0] &&
        mshr_line_addr[0] == lookup_line_addr;
    wire mshr1_match = mshr_valid[1] &&
        mshr_line_addr[1] == lookup_line_addr;
    wire mshr_match_slot = !mshr0_match;
    wire mshr_available = !mshr_valid[0] || !mshr_valid[1];
    wire mshr_free_slot = mshr_valid[0];

    wire mshr0_request =
        mshr_valid[0] && !mshr_issued[0] && !mshr_complete[0];
    wire mshr1_request =
        mshr_valid[1] && !mshr_issued[1] && !mshr_complete[1];
    wire selected_mem_slot = !mshr0_request;

    wire completion0_pending =
        mshr_valid[0] && mshr_complete[0] && mshr_waiters[0] != 0;
    wire completion1_pending =
        mshr_valid[1] && mshr_complete[1] && mshr_waiters[1] != 0;
    wire completion_pending = completion0_pending || completion1_pending;
    wire completion_slot = !completion0_pending;
    wire [3:0] completion_waiters = mshr_waiters[completion_slot];
    wire [1:0] completion_lane = first_waiter(completion_waiters);

    wire response_finishing = response_active && rsp_ready &&
        (response_resp != AXI_RESP_OKAY || response_beat == LINE_BEATS - 1);
    wire response_slot_available = !response_active || response_finishing;
    wire completion_start = response_slot_available && completion_pending;
    wire lookup_hit_start = response_slot_available && !completion_pending &&
        lookup_state == LOOKUP_DECIDE && lookup_hit_q;

    wire [LINE_BITS-1:0] incoming_fill_line = insert_fill_beat(
        mshr_fill_data[mem_read_response_slot],
        mshr_fill_beat[mem_read_response_slot], mem_read_rdata);
    wire incoming_fill_last = mem_read_rlast ||
        mshr_fill_beat[mem_read_response_slot] == LINE_BEATS - 1;
    wire incoming_fill_error = mshr_error[mem_read_response_slot] ||
        mem_read_rresp != AXI_RESP_OKAY;
    wire cache_generation_fill_write = !flush && !cache_init_active &&
        fill_commit_valid;
    wire cache_generation_write = cache_init_active ||
        cache_generation_fill_write;
    wire [BANK_INDEX_WIDTH-1:0] cache_generation_write_index =
        cache_init_active ? cache_init_index :
        fill_commit_index;
    wire [GENERATION_WIDTH-1:0] cache_generation_write_data =
        cache_init_active ? {GENERATION_WIDTH{1'b0}} :
        cache_generation_current;

    assign req_grant = queue_push;
    assign rsp_lane = response_lane;
    assign rsp_resp = response_resp;
    assign rsp_valid = response_active;
    assign mem_read_req = mshr0_request || mshr1_request;
    assign mem_read_slot = selected_mem_slot;
    assign mem_read_addr = mshr_line_addr[selected_mem_slot];
    assign mem_read_rready =
        mshr_valid[mem_read_response_slot] &&
        mshr_issued[mem_read_response_slot] &&
        !mshr_complete[mem_read_response_slot];
    assign busy = cache_init_active || lookup_state != LOOKUP_IDLE ||
        queue_count != 0 || mshr_valid != 0 || response_active;
    assign read_outstanding =
        {1'b0, mshr_valid[0] && mshr_issued[0] && !mshr_complete[0]} +
        {1'b0, mshr_valid[1] && mshr_issued[1] && !mshr_complete[1]};

    assign rsp_data = response_data;

    // One explicit write port lets Vivado infer metadata as a simple
    // dual-port BRAM. The scrubber and normal fills arbitrate before the RAM
    // instead of appearing as unrelated writes in the sequential process.
    always @(posedge clk) begin
        if (cache_generation_write)
            cache_generation[cache_generation_write_index] <=
                cache_generation_write_data;
        if (cache_generation_fill_write) begin
            cache_data[fill_commit_index] <= fill_commit_data;
            cache_tag[fill_commit_index] <= fill_commit_tag;
        end
    end

    // These fields are visible only through queue/MSHR/response valid state.
    // Keep the wide payload outside reset and flush control so every L2 bank
    // does not distribute those controls across its address and line data.
    always @(posedge clk) begin
        if (queue_push) begin
            queue_addr[queue_tail] <= req_addr;
            queue_lane[queue_tail] <= req_lane;
        end

        if (queue_pop) begin
            lookup_lane <= queue_lane[queue_head];
            lookup_addr <= queue_addr[queue_head];
            lookup_index <= queue_addr[queue_head][
                TAG_LSB-1:LINE_OFFSET_BITS+BANK_BITS];
            lookup_tag <= queue_addr[queue_head][ADDR_WIDTH-1:TAG_LSB];
        end

        if (lookup_state == LOOKUP_READ) begin
            cache_read_data <= cache_data[lookup_index];
            cache_read_tag <= cache_tag[lookup_index];
            cache_read_generation <= cache_generation[lookup_index];
        end

        if (completion_start) begin
            response_data <= mshr_fill_data[completion_slot];
            response_lane <= completion_lane;
        end else if (lookup_hit_start) begin
            response_data <= cache_read_data;
            response_lane <= lookup_lane;
        end

        if (mem_read_rvalid && mem_read_rready) begin
            mshr_fill_data[mem_read_response_slot] <= incoming_fill_line;
            if (incoming_fill_last && !incoming_fill_error) begin
                fill_commit_index <= mshr_index[mem_read_response_slot];
                fill_commit_tag <= mshr_tag[mem_read_response_slot];
                fill_commit_data <= incoming_fill_line;
            end
        end

        if (lookup_state == LOOKUP_DECIDE && !lookup_hit_q &&
            !mshr0_match && !mshr1_match && mshr_available) begin
            mshr_line_addr[mshr_free_slot] <= lookup_line_addr;
            mshr_index[mshr_free_slot] <= lookup_index;
            mshr_tag[mshr_free_slot] <= lookup_tag;
            mshr_fill_data[mshr_free_slot] <= {LINE_BITS{1'b0}};
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            lookup_state <= LOOKUP_IDLE;
            queue_head <= 2'd0;
            queue_tail <= 2'd0;
            queue_count <= 3'd0;
            lookup_hit_q <= 1'b0;
            cache_generation_current <=
                {{(GENERATION_WIDTH-1){1'b0}}, 1'b1};
            cache_init_active <= 1'b1;
            cache_init_index <= {BANK_INDEX_WIDTH{1'b0}};
            mshr_valid <= 2'b00;
            mshr_issued <= 2'b00;
            mshr_complete <= 2'b00;
            mshr_error <= 2'b00;
            mshr_waiters[0] <= 4'b0000;
            mshr_waiters[1] <= 4'b0000;
            mshr_fill_beat[0] <= 2'd0;
            mshr_fill_beat[1] <= 2'd0;
            mshr_error_resp[0] <= AXI_RESP_OKAY;
            mshr_error_resp[1] <= AXI_RESP_OKAY;
            response_active <= 1'b0;
            response_beat <= 2'd0;
            response_resp <= AXI_RESP_OKAY;
            fill_commit_valid <= 1'b0;
            hit_event <= 1'b0;
            miss_event <= 1'b0;
            fill_event <= 1'b0;
        end else begin
            hit_event <= 1'b0;
            miss_event <= 1'b0;
            fill_event <= 1'b0;
            fill_commit_valid <= 1'b0;

            if (cache_init_active) begin
                if (cache_init_index == CACHE_LAST_INDEX) begin
                    cache_init_active <= 1'b0;
                    cache_init_index <= {BANK_INDEX_WIDTH{1'b0}};
                end else begin
                    cache_init_index <= cache_init_index + 1'b1;
                end
            end

            if (flush) begin
                lookup_state <= LOOKUP_IDLE;
                queue_head <= 2'd0;
                queue_tail <= 2'd0;
                queue_count <= 3'd0;
                mshr_valid <= 2'b00;
                mshr_issued <= 2'b00;
                mshr_complete <= 2'b00;
                mshr_waiters[0] <= 4'b0000;
                mshr_waiters[1] <= 4'b0000;
                response_active <= 1'b0;
                fill_commit_valid <= 1'b0;
                if (cache_generation_current == GENERATION_LAST) begin
                    cache_generation_current <=
                        {{(GENERATION_WIDTH-1){1'b0}}, 1'b1};
                    cache_init_active <= 1'b1;
                    cache_init_index <= {BANK_INDEX_WIDTH{1'b0}};
                end else begin
                    cache_generation_current <=
                        cache_generation_current + 1'b1;
                end
            end else if (!cache_init_active) begin
                if (queue_push) begin
                    queue_tail <= queue_tail + 2'd1;
                end
                if (queue_pop)
                    queue_head <= queue_head + 2'd1;

                case ({queue_push, queue_pop})
                    2'b10: queue_count <= queue_count + 3'd1;
                    2'b01: queue_count <= queue_count - 3'd1;
                    default: begin end
                endcase

                if (response_active && rsp_ready) begin
                    if (response_resp != AXI_RESP_OKAY ||
                        response_beat == LINE_BEATS - 1) begin
                        response_active <= 1'b0;
                    end else begin
                        response_beat <= response_beat + 2'd1;
                    end
                end

                if (completion_start) begin
                    response_resp <= mshr_error[completion_slot] ?
                        mshr_error_resp[completion_slot] : AXI_RESP_OKAY;
                    response_beat <= 2'd0;
                    response_active <= 1'b1;
                end else if (lookup_hit_start) begin
                    response_resp <= AXI_RESP_OKAY;
                    response_beat <= 2'd0;
                    response_active <= 1'b1;
                end

                if (mem_read_grant)
                    mshr_issued[mem_read_grant_slot] <= 1'b1;

                if (mem_read_rvalid && mem_read_rready) begin
                    if (mem_read_rresp != AXI_RESP_OKAY) begin
                        mshr_error[mem_read_response_slot] <= 1'b1;
                        mshr_error_resp[mem_read_response_slot] <=
                            mem_read_rresp;
                    end
                    if (incoming_fill_last) begin
                        mshr_complete[mem_read_response_slot] <= 1'b1;
                        if (!incoming_fill_error) begin
                            fill_commit_valid <= 1'b1;
                            fill_event <= 1'b1;
                        end
                    end else begin
                        mshr_fill_beat[mem_read_response_slot] <=
                            mshr_fill_beat[mem_read_response_slot] + 2'd1;
                    end
                end

                if (completion_start) begin
                    mshr_waiters[completion_slot][completion_lane] <= 1'b0;
                    if ((completion_waiters &
                         ~(4'b0001 << completion_lane)) == 0) begin
                        mshr_valid[completion_slot] <= 1'b0;
                        mshr_issued[completion_slot] <= 1'b0;
                        mshr_complete[completion_slot] <= 1'b0;
                    end
                end

                case (lookup_state)
                    LOOKUP_IDLE: begin
                        if (queue_pop) begin
                            lookup_state <= LOOKUP_READ;
                        end
                    end

                    LOOKUP_READ: begin
                        lookup_state <= LOOKUP_CHECK;
                    end

                    LOOKUP_CHECK: begin
                        // Isolate the BRAM tag/generation comparison from the
                        // MSHR allocation and response control fanout.
                        lookup_hit_q <= lookup_hit;
                        lookup_state <= LOOKUP_DECIDE;
                    end

                    LOOKUP_DECIDE: begin
                        if (lookup_hit_q) begin
                            if (lookup_hit_start) begin
                                hit_event <= 1'b1;
                                lookup_state <= LOOKUP_IDLE;
                            end
                        end else if (mshr0_match || mshr1_match) begin
                            if (mshr_complete[mshr_match_slot]) begin
                                lookup_state <= LOOKUP_READ;
                            end else begin
                                mshr_waiters[mshr_match_slot][lookup_lane] <=
                                    1'b1;
                                miss_event <= 1'b1;
                                lookup_state <= LOOKUP_IDLE;
                            end
                        end else if (mshr_available) begin
                            mshr_valid[mshr_free_slot] <= 1'b1;
                            mshr_issued[mshr_free_slot] <= 1'b0;
                            mshr_complete[mshr_free_slot] <= 1'b0;
                            mshr_error[mshr_free_slot] <= 1'b0;
                            mshr_waiters[mshr_free_slot] <=
                                4'b0001 << lookup_lane;
                            mshr_fill_beat[mshr_free_slot] <= 2'd0;
                            mshr_error_resp[mshr_free_slot] <= AXI_RESP_OKAY;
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
