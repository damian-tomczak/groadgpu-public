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
