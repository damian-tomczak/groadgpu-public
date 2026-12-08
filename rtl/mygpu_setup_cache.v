`timescale 1ns / 1ps

module mygpu_setup_cache #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer SET_INDEX_WIDTH = 4
) (
    input wire clk,
    input wire resetn,
    input wire flush,

    input wire lane0_req,
    input wire [31:0] lane0_triangle,
    output wire lane0_grant,
    output wire [DATA_WIDTH-1:0] lane0_rdata,
    output wire [1:0] lane0_rresp,
    output wire lane0_rlast,
    output wire lane0_rvalid,

    input wire lane1_req,
    input wire [31:0] lane1_triangle,
    output wire lane1_grant,
    output wire [DATA_WIDTH-1:0] lane1_rdata,
    output wire [1:0] lane1_rresp,
    output wire lane1_rlast,
    output wire lane1_rvalid,

    input wire lane2_req,
    input wire [31:0] lane2_triangle,
    output wire lane2_grant,
    output wire [DATA_WIDTH-1:0] lane2_rdata,
    output wire [1:0] lane2_rresp,
    output wire lane2_rlast,
    output wire lane2_rvalid,

    input wire lane3_req,
    input wire [31:0] lane3_triangle,
    output wire lane3_grant,
    output wire [DATA_WIDTH-1:0] lane3_rdata,
    output wire [1:0] lane3_rresp,
    output wire lane3_rlast,
    output wire lane3_rvalid,

    output reg mem_read_req,
    output reg [ADDR_WIDTH-1:0] mem_read_addr,
    output reg [1:0] mem_read_id,
    input wire mem_read_grant,
    input wire [1:0] mem_read_grant_id,
    input wire [1:0] mem_read_response_id,
    input wire [DATA_WIDTH-1:0] mem_read_rdata,
    input wire [1:0] mem_read_rresp,
    input wire mem_read_rlast,
    input wire mem_read_rvalid,
    output wire mem_read_rready,

    output wire busy,
    output reg [31:0] debug_hits,
    output reg [31:0] debug_misses,
    output reg [31:0] debug_fills,
    output reg [31:0] debug_coalesced
);

    reg [3:0] lane_grant_q;
    wire [3:0] lane_req_eligible = {
        lane3_req, lane2_req, lane1_req, lane0_req
    } & ~lane_grant_q;

    wire [3:0] bank0_lane_mask = {
        lane_req_eligible[3] && lane3_triangle[1:0] == 2'd0,
        lane_req_eligible[2] && lane2_triangle[1:0] == 2'd0,
        lane_req_eligible[1] && lane1_triangle[1:0] == 2'd0,
        lane_req_eligible[0] && lane0_triangle[1:0] == 2'd0
    };
    wire [3:0] bank1_lane_mask = {
        lane_req_eligible[3] && lane3_triangle[1:0] == 2'd1,
        lane_req_eligible[2] && lane2_triangle[1:0] == 2'd1,
        lane_req_eligible[1] && lane1_triangle[1:0] == 2'd1,
        lane_req_eligible[0] && lane0_triangle[1:0] == 2'd1
    };
    wire [3:0] bank2_lane_mask = {
        lane_req_eligible[3] && lane3_triangle[1:0] == 2'd2,
        lane_req_eligible[2] && lane2_triangle[1:0] == 2'd2,
        lane_req_eligible[1] && lane1_triangle[1:0] == 2'd2,
        lane_req_eligible[0] && lane0_triangle[1:0] == 2'd2
    };
    wire [3:0] bank3_lane_mask = {
        lane_req_eligible[3] && lane3_triangle[1:0] == 2'd3,
        lane_req_eligible[2] && lane2_triangle[1:0] == 2'd3,
        lane_req_eligible[1] && lane1_triangle[1:0] == 2'd3,
        lane_req_eligible[0] && lane0_triangle[1:0] == 2'd3
    };

    reg [1:0] bank0_request_rr;
    reg [1:0] bank1_request_rr;
    reg [1:0] bank2_request_rr;
    reg [1:0] bank3_request_rr;
    reg [1:0] mem_request_rr;
    reg bank0_request_valid;
    reg bank1_request_valid;
    reg bank2_request_valid;
    reg bank3_request_valid;
    reg [31:0] bank0_request_triangle;
    reg [31:0] bank1_request_triangle;
    reg [31:0] bank2_request_triangle;
    reg [31:0] bank3_request_triangle;
    reg [1:0] bank0_request_lane;
    reg [1:0] bank1_request_lane;
    reg [1:0] bank2_request_lane;
    reg [1:0] bank3_request_lane;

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

    wire [2:0] bank0_pick =
        pick_round_robin(bank0_lane_mask, bank0_request_rr);
    wire [2:0] bank1_pick =
        pick_round_robin(bank1_lane_mask, bank1_request_rr);
    wire [2:0] bank2_pick =
        pick_round_robin(bank2_lane_mask, bank2_request_rr);
    wire [2:0] bank3_pick =
        pick_round_robin(bank3_lane_mask, bank3_request_rr);
    wire [31:0] bank0_req_triangle =
        bank0_pick[1:0] == 2'd0 ? lane0_triangle :
        bank0_pick[1:0] == 2'd1 ? lane1_triangle :
        bank0_pick[1:0] == 2'd2 ? lane2_triangle : lane3_triangle;
    wire [31:0] bank1_req_triangle =
        bank1_pick[1:0] == 2'd0 ? lane0_triangle :
        bank1_pick[1:0] == 2'd1 ? lane1_triangle :
        bank1_pick[1:0] == 2'd2 ? lane2_triangle : lane3_triangle;
    wire [31:0] bank2_req_triangle =
        bank2_pick[1:0] == 2'd0 ? lane0_triangle :
        bank2_pick[1:0] == 2'd1 ? lane1_triangle :
        bank2_pick[1:0] == 2'd2 ? lane2_triangle : lane3_triangle;
    wire [31:0] bank3_req_triangle =
        bank3_pick[1:0] == 2'd0 ? lane0_triangle :
        bank3_pick[1:0] == 2'd1 ? lane1_triangle :
        bank3_pick[1:0] == 2'd2 ? lane2_triangle : lane3_triangle;

    wire bank0_req_grant;
    wire bank1_req_grant;
    wire bank2_req_grant;
    wire bank3_req_grant;
    wire bank0_request_ready =
        !bank0_request_valid || bank0_req_grant;
    wire bank1_request_ready =
        !bank1_request_valid || bank1_req_grant;
    wire bank2_request_ready =
        !bank2_request_valid || bank2_req_grant;
    wire bank3_request_ready =
        !bank3_request_valid || bank3_req_grant;
    wire bank0_request_accept =
        bank0_pick[2] && bank0_request_ready && !flush;
    wire bank1_request_accept =
        bank1_pick[2] && bank1_request_ready && !flush;
    wire bank2_request_accept =
        bank2_pick[2] && bank2_request_ready && !flush;
    wire bank3_request_accept =
        bank3_pick[2] && bank3_request_ready && !flush;
    wire bank0_mem_req;
    wire bank1_mem_req;
    wire bank2_mem_req;
    wire bank3_mem_req;
    wire [ADDR_WIDTH-1:0] bank0_mem_addr;
    wire [ADDR_WIDTH-1:0] bank1_mem_addr;
    wire [ADDR_WIDTH-1:0] bank2_mem_addr;
    wire [ADDR_WIDTH-1:0] bank3_mem_addr;
    wire bank0_mem_rready;
    wire bank1_mem_rready;
    wire bank2_mem_rready;
    wire bank3_mem_rready;
    wire bank0_busy;
    wire bank1_busy;
    wire bank2_busy;
    wire bank3_busy;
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
    wire bank0_coalesced_event;
    wire bank1_coalesced_event;
    wire bank2_coalesced_event;
    wire bank3_coalesced_event;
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
    wire bank0_rsp_last;
    wire bank1_rsp_last;
    wire bank2_rsp_last;
    wire bank3_rsp_last;
    wire bank0_rsp_valid;
    wire bank1_rsp_valid;
    wire bank2_rsp_valid;
    wire bank3_rsp_valid;

    wire bank0_mem_grant =
        mem_read_grant && mem_read_grant_id == 2'd0;
    wire bank1_mem_grant =
        mem_read_grant && mem_read_grant_id == 2'd1;
    wire bank2_mem_grant =
        mem_read_grant && mem_read_grant_id == 2'd2;
    wire bank3_mem_grant =
        mem_read_grant && mem_read_grant_id == 2'd3;
    wire bank0_mem_rvalid =
        mem_read_rvalid && mem_read_response_id == 2'd0;
    wire bank1_mem_rvalid =
        mem_read_rvalid && mem_read_response_id == 2'd1;
    wire bank2_mem_rvalid =
        mem_read_rvalid && mem_read_response_id == 2'd2;
    wire bank3_mem_rvalid =
        mem_read_rvalid && mem_read_response_id == 2'd3;

    mygpu_setup_cache_bank #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .SET_INDEX_WIDTH(SET_INDEX_WIDTH)
    ) bank0 (
        .clk(clk), .resetn(resetn), .flush(flush),
        .req_valid(bank0_request_valid),
        .req_triangle(bank0_request_triangle),
        .req_lane(bank0_request_lane), .req_grant(bank0_req_grant),
        .rsp_lane(bank0_rsp_lane), .rsp_data(bank0_rsp_data),
        .rsp_resp(bank0_rsp_resp), .rsp_last(bank0_rsp_last),
        .rsp_valid(bank0_rsp_valid),
        .mem_read_req(bank0_mem_req), .mem_read_addr(bank0_mem_addr),
        .mem_read_grant(bank0_mem_grant),
        .mem_read_rdata(mem_read_rdata), .mem_read_rresp(mem_read_rresp),
        .mem_read_rlast(mem_read_rlast),
        .mem_read_rvalid(bank0_mem_rvalid),
        .mem_read_rready(bank0_mem_rready),
        .busy(bank0_busy), .hit_event(bank0_hit_event),
        .miss_event(bank0_miss_event), .fill_event(bank0_fill_event),
        .coalesced_event(bank0_coalesced_event)
    );

    mygpu_setup_cache_bank #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .SET_INDEX_WIDTH(SET_INDEX_WIDTH)
    ) bank1 (
        .clk(clk), .resetn(resetn), .flush(flush),
        .req_valid(bank1_request_valid),
        .req_triangle(bank1_request_triangle),
        .req_lane(bank1_request_lane), .req_grant(bank1_req_grant),
        .rsp_lane(bank1_rsp_lane), .rsp_data(bank1_rsp_data),
        .rsp_resp(bank1_rsp_resp), .rsp_last(bank1_rsp_last),
        .rsp_valid(bank1_rsp_valid),
        .mem_read_req(bank1_mem_req), .mem_read_addr(bank1_mem_addr),
        .mem_read_grant(bank1_mem_grant),
        .mem_read_rdata(mem_read_rdata), .mem_read_rresp(mem_read_rresp),
        .mem_read_rlast(mem_read_rlast),
        .mem_read_rvalid(bank1_mem_rvalid),
        .mem_read_rready(bank1_mem_rready),
        .busy(bank1_busy), .hit_event(bank1_hit_event),
        .miss_event(bank1_miss_event), .fill_event(bank1_fill_event),
        .coalesced_event(bank1_coalesced_event)
    );

    mygpu_setup_cache_bank #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .SET_INDEX_WIDTH(SET_INDEX_WIDTH)
    ) bank2 (
        .clk(clk), .resetn(resetn), .flush(flush),
        .req_valid(bank2_request_valid),
        .req_triangle(bank2_request_triangle),
        .req_lane(bank2_request_lane), .req_grant(bank2_req_grant),
        .rsp_lane(bank2_rsp_lane), .rsp_data(bank2_rsp_data),
        .rsp_resp(bank2_rsp_resp), .rsp_last(bank2_rsp_last),
        .rsp_valid(bank2_rsp_valid),
        .mem_read_req(bank2_mem_req), .mem_read_addr(bank2_mem_addr),
        .mem_read_grant(bank2_mem_grant),
        .mem_read_rdata(mem_read_rdata), .mem_read_rresp(mem_read_rresp),
        .mem_read_rlast(mem_read_rlast),
        .mem_read_rvalid(bank2_mem_rvalid),
        .mem_read_rready(bank2_mem_rready),
        .busy(bank2_busy), .hit_event(bank2_hit_event),
        .miss_event(bank2_miss_event), .fill_event(bank2_fill_event),
        .coalesced_event(bank2_coalesced_event)
    );

    mygpu_setup_cache_bank #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .SET_INDEX_WIDTH(SET_INDEX_WIDTH)
    ) bank3 (
        .clk(clk), .resetn(resetn), .flush(flush),
        .req_valid(bank3_request_valid),
        .req_triangle(bank3_request_triangle),
        .req_lane(bank3_request_lane), .req_grant(bank3_req_grant),
        .rsp_lane(bank3_rsp_lane), .rsp_data(bank3_rsp_data),
        .rsp_resp(bank3_rsp_resp), .rsp_last(bank3_rsp_last),
        .rsp_valid(bank3_rsp_valid),
        .mem_read_req(bank3_mem_req), .mem_read_addr(bank3_mem_addr),
        .mem_read_grant(bank3_mem_grant),
        .mem_read_rdata(mem_read_rdata), .mem_read_rresp(mem_read_rresp),
        .mem_read_rlast(mem_read_rlast),
        .mem_read_rvalid(bank3_mem_rvalid),
        .mem_read_rready(bank3_mem_rready),
        .busy(bank3_busy), .hit_event(bank3_hit_event),
        .miss_event(bank3_miss_event), .fill_event(bank3_fill_event),
        .coalesced_event(bank3_coalesced_event)
    );

    wire lane0_grant_now =
        (bank0_request_accept && bank0_pick[1:0] == 2'd0) ||
        (bank1_request_accept && bank1_pick[1:0] == 2'd0) ||
        (bank2_request_accept && bank2_pick[1:0] == 2'd0) ||
        (bank3_request_accept && bank3_pick[1:0] == 2'd0);
    wire lane1_grant_now =
        (bank0_request_accept && bank0_pick[1:0] == 2'd1) ||
        (bank1_request_accept && bank1_pick[1:0] == 2'd1) ||
        (bank2_request_accept && bank2_pick[1:0] == 2'd1) ||
        (bank3_request_accept && bank3_pick[1:0] == 2'd1);
    wire lane2_grant_now =
        (bank0_request_accept && bank0_pick[1:0] == 2'd2) ||
        (bank1_request_accept && bank1_pick[1:0] == 2'd2) ||
        (bank2_request_accept && bank2_pick[1:0] == 2'd2) ||
        (bank3_request_accept && bank3_pick[1:0] == 2'd2);
    wire lane3_grant_now =
        (bank0_request_accept && bank0_pick[1:0] == 2'd3) ||
        (bank1_request_accept && bank1_pick[1:0] == 2'd3) ||
        (bank2_request_accept && bank2_pick[1:0] == 2'd3) ||
        (bank3_request_accept && bank3_pick[1:0] == 2'd3);
    wire [3:0] lane_grant_now = {
        lane3_grant_now, lane2_grant_now,
        lane1_grant_now, lane0_grant_now
    };

    assign lane0_grant = lane_grant_q[0];
    assign lane1_grant = lane_grant_q[1];
    assign lane2_grant = lane_grant_q[2];
    assign lane3_grant = lane_grant_q[3];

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
    assign lane0_rlast = bank0_to_lane0 ? bank0_rsp_last :
        bank1_to_lane0 ? bank1_rsp_last :
        bank2_to_lane0 ? bank2_rsp_last : bank3_rsp_last;
    assign lane1_rlast = bank0_to_lane1 ? bank0_rsp_last :
        bank1_to_lane1 ? bank1_rsp_last :
        bank2_to_lane1 ? bank2_rsp_last : bank3_rsp_last;
    assign lane2_rlast = bank0_to_lane2 ? bank0_rsp_last :
        bank1_to_lane2 ? bank1_rsp_last :
        bank2_to_lane2 ? bank2_rsp_last : bank3_rsp_last;
    assign lane3_rlast = bank0_to_lane3 ? bank0_rsp_last :
        bank1_to_lane3 ? bank1_rsp_last :
        bank2_to_lane3 ? bank2_rsp_last : bank3_rsp_last;

    wire [3:0] bank_mem_request_mask = {
        bank3_mem_req, bank2_mem_req, bank1_mem_req, bank0_mem_req};
    wire [2:0] mem_pick =
        pick_round_robin(bank_mem_request_mask, mem_request_rr);
    wire [3:0] mem_refill_mask = bank_mem_request_mask &
        ~(4'b0001 << mem_read_id);
    wire [2:0] mem_refill_pick = pick_round_robin(
        mem_refill_mask, mem_read_id + 2'd1);
    wire mem_slot_refill = mem_read_req && mem_read_grant &&
        mem_refill_pick[2];
    wire [2:0] mem_slot_pick = mem_slot_refill ?
        mem_refill_pick : mem_pick;
    wire mem_slot_load = (!mem_read_req && mem_pick[2]) ||
        mem_slot_refill;

    // Register one selected miss before the shared DDR backend. The selected
    // command remains stable until grant, cutting the four-bank round-robin
    // and address mux away from the downstream AXI request-capture path.
    always @(posedge clk) begin
        if (mem_slot_load) begin
            mem_read_id <= mem_slot_pick[1:0];
            case (mem_slot_pick[1:0])
                2'd0: mem_read_addr <= bank0_mem_addr;
                2'd1: mem_read_addr <= bank1_mem_addr;
                2'd2: mem_read_addr <= bank2_mem_addr;
                default: mem_read_addr <= bank3_mem_addr;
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
        mem_read_response_id == 2'd0 ? bank0_mem_rready :
        mem_read_response_id == 2'd1 ? bank1_mem_rready :
        mem_read_response_id == 2'd2 ? bank2_mem_rready :
                                       bank3_mem_rready;
    assign busy = bank0_busy || bank1_busy || bank2_busy || bank3_busy ||
        bank0_request_valid || bank1_request_valid ||
        bank2_request_valid || bank3_request_valid;

    wire [2:0] hit_events = {2'd0, bank0_hit_event} +
        {2'd0, bank1_hit_event} + {2'd0, bank2_hit_event} +
        {2'd0, bank3_hit_event};
    wire [2:0] miss_events = {2'd0, bank0_miss_event} +
        {2'd0, bank1_miss_event} + {2'd0, bank2_miss_event} +
        {2'd0, bank3_miss_event};
    wire [2:0] fill_events = {2'd0, bank0_fill_event} +
        {2'd0, bank1_fill_event} + {2'd0, bank2_fill_event} +
        {2'd0, bank3_fill_event};
    wire [2:0] coalesced_events = {2'd0, bank0_coalesced_event} +
        {2'd0, bank1_coalesced_event} +
        {2'd0, bank2_coalesced_event} +
        {2'd0, bank3_coalesced_event};

    always @(posedge clk) begin
        if (!resetn) begin
            lane_grant_q <= 4'b0000;
            bank0_request_valid <= 1'b0;
            bank1_request_valid <= 1'b0;
            bank2_request_valid <= 1'b0;
            bank3_request_valid <= 1'b0;
            bank0_request_rr <= 2'd0;
            bank1_request_rr <= 2'd1;
            bank2_request_rr <= 2'd2;
            bank3_request_rr <= 2'd3;
            mem_request_rr <= 2'd0;
            debug_hits <= 32'd0;
            debug_misses <= 32'd0;
            debug_fills <= 32'd0;
            debug_coalesced <= 32'd0;
        end else begin
            // End shared arbitration at a local register. Masking a lane
            // during its grant pulse prevents the held request from being
            // queued twice before the backend advances to its response state.
            lane_grant_q <= flush ? 4'b0000 : lane_grant_now;
            if (flush) begin
                bank0_request_valid <= 1'b0;
                bank1_request_valid <= 1'b0;
                bank2_request_valid <= 1'b0;
                bank3_request_valid <= 1'b0;
            end else begin
                if (bank0_request_ready) begin
                    bank0_request_valid <= bank0_pick[2];
                    if (bank0_pick[2]) begin
                        bank0_request_triangle <= bank0_req_triangle;
                        bank0_request_lane <= bank0_pick[1:0];
                    end
                end
                if (bank1_request_ready) begin
                    bank1_request_valid <= bank1_pick[2];
                    if (bank1_pick[2]) begin
                        bank1_request_triangle <= bank1_req_triangle;
                        bank1_request_lane <= bank1_pick[1:0];
                    end
                end
                if (bank2_request_ready) begin
                    bank2_request_valid <= bank2_pick[2];
                    if (bank2_pick[2]) begin
                        bank2_request_triangle <= bank2_req_triangle;
                        bank2_request_lane <= bank2_pick[1:0];
                    end
                end
                if (bank3_request_ready) begin
                    bank3_request_valid <= bank3_pick[2];
                    if (bank3_pick[2]) begin
                        bank3_request_triangle <= bank3_req_triangle;
                        bank3_request_lane <= bank3_pick[1:0];
                    end
                end
            end
            if (bank0_request_accept)
                bank0_request_rr <= bank0_pick[1:0] + 2'd1;
            if (bank1_request_accept)
                bank1_request_rr <= bank1_pick[1:0] + 2'd1;
            if (bank2_request_accept)
                bank2_request_rr <= bank2_pick[1:0] + 2'd1;
            if (bank3_request_accept)
                bank3_request_rr <= bank3_pick[1:0] + 2'd1;
            if (mem_read_grant)
                mem_request_rr <= mem_read_grant_id + 2'd1;

            debug_hits <= debug_hits + {{29{1'b0}}, hit_events};
            debug_misses <= debug_misses + {{29{1'b0}}, miss_events};
            debug_fills <= debug_fills + {{29{1'b0}}, fill_events};
            debug_coalesced <= debug_coalesced +
                {{29{1'b0}}, coalesced_events};
        end
    end

endmodule
