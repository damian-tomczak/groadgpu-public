`timescale 1ns / 1ps

module mygpu_texture_read_arbiter #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128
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

    output wire mem_read_req,
    output wire [ADDR_WIDTH-1:0] mem_read_addr,
    output wire [2:0] mem_read_id,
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

    reg [1:0] request_rr;
    reg [3:0] outstanding;
    reg pick_valid;
    reg [1:0] pick_lane;
    reg [ADDR_WIDTH-1:0] pick_addr;
    reg request_valid_q;
    reg [1:0] request_lane_q;
    reg [ADDR_WIDTH-1:0] request_addr_q;

    wire [3:0] eligible = {
        lane3_req && !outstanding[3],
        lane2_req && !outstanding[2],
        lane1_req && !outstanding[1],
        lane0_req && !outstanding[0]
    };
    wire [2:0] outstanding_count =
        {2'd0, outstanding[0]} + {2'd0, outstanding[1]} +
        {2'd0, outstanding[2]} + {2'd0, outstanding[3]};
    wire grant_fire = request_valid_q && mem_read_grant;
    wire response_fire = mem_read_rvalid && mem_read_rready;
    wire response_complete = response_fire && mem_read_rlast;
    wire [1:0] response_lane = mem_read_response_id[1:0];
    wire [3:0] granted_lane_mask = grant_fire ?
        (4'b0001 << request_lane_q) : 4'b0000;
    wire [3:0] pick_eligible = eligible & ~granted_lane_mask;

    always @* begin
        pick_valid = 1'b0;
        pick_lane = request_rr;
        case (request_rr)
            2'd0: begin
                if (pick_eligible[0]) begin pick_valid = 1'b1; pick_lane = 2'd0; end
                else if (pick_eligible[1]) begin pick_valid = 1'b1; pick_lane = 2'd1; end
                else if (pick_eligible[2]) begin pick_valid = 1'b1; pick_lane = 2'd2; end
                else if (pick_eligible[3]) begin pick_valid = 1'b1; pick_lane = 2'd3; end
            end
            2'd1: begin
                if (pick_eligible[1]) begin pick_valid = 1'b1; pick_lane = 2'd1; end
                else if (pick_eligible[2]) begin pick_valid = 1'b1; pick_lane = 2'd2; end
                else if (pick_eligible[3]) begin pick_valid = 1'b1; pick_lane = 2'd3; end
                else if (pick_eligible[0]) begin pick_valid = 1'b1; pick_lane = 2'd0; end
            end
            2'd2: begin
                if (pick_eligible[2]) begin pick_valid = 1'b1; pick_lane = 2'd2; end
                else if (pick_eligible[3]) begin pick_valid = 1'b1; pick_lane = 2'd3; end
                else if (pick_eligible[0]) begin pick_valid = 1'b1; pick_lane = 2'd0; end
                else if (pick_eligible[1]) begin pick_valid = 1'b1; pick_lane = 2'd1; end
            end
            default: begin
                if (pick_eligible[3]) begin pick_valid = 1'b1; pick_lane = 2'd3; end
                else if (pick_eligible[0]) begin pick_valid = 1'b1; pick_lane = 2'd0; end
                else if (pick_eligible[1]) begin pick_valid = 1'b1; pick_lane = 2'd1; end
                else if (pick_eligible[2]) begin pick_valid = 1'b1; pick_lane = 2'd2; end
            end
        endcase

        case (pick_lane)
            2'd0: pick_addr = lane0_addr;
            2'd1: pick_addr = lane1_addr;
            2'd2: pick_addr = lane2_addr;
            default: pick_addr = lane3_addr;
        endcase
    end

    // Register the selected lane before backend admission. This prevents a
    // lane FIFO occupancy bit from travelling through round-robin selection
    // and backend capture back into that FIFO's payload enables.
    assign mem_read_req = request_valid_q;
    assign mem_read_addr = request_addr_q;
    assign mem_read_id = {1'b0, request_lane_q};
    assign lane0_grant = grant_fire && mem_read_grant_id[1:0] == 2'd0;
    assign lane1_grant = grant_fire && mem_read_grant_id[1:0] == 2'd1;
    assign lane2_grant = grant_fire && mem_read_grant_id[1:0] == 2'd2;
    assign lane3_grant = grant_fire && mem_read_grant_id[1:0] == 2'd3;

    assign lane0_rvalid = mem_read_rvalid && response_lane == 2'd0;
    assign lane1_rvalid = mem_read_rvalid && response_lane == 2'd1;
    assign lane2_rvalid = mem_read_rvalid && response_lane == 2'd2;
    assign lane3_rvalid = mem_read_rvalid && response_lane == 2'd3;
    assign lane0_rdata = mem_read_rdata;
    assign lane1_rdata = mem_read_rdata;
    assign lane2_rdata = mem_read_rdata;
    assign lane3_rdata = mem_read_rdata;
    assign lane0_rresp = mem_read_rresp;
    assign lane1_rresp = mem_read_rresp;
    assign lane2_rresp = mem_read_rresp;
    assign lane3_rresp = mem_read_rresp;
    assign mem_read_rready = response_lane == 2'd0 ? lane0_rready :
        response_lane == 2'd1 ? lane1_rready :
        response_lane == 2'd2 ? lane2_rready : lane3_rready;
    assign busy = request_valid_q || |outstanding || |eligible;

    always @(posedge clk) begin
        if (!resetn) begin
            request_rr <= 2'd0;
            outstanding <= 4'b0000;
            request_valid_q <= 1'b0;
            request_lane_q <= 2'd0;
            request_addr_q <= {ADDR_WIDTH{1'b0}};
            debug_hits <= 32'd0;
            debug_misses <= 32'd0;
            debug_fills <= 32'd0;
            debug_flushes <= 32'd0;
            debug_mem_reads <= 32'd0;
            debug_bank_stalls <= 32'd0;
            debug_max_outstanding <= 32'd0;
            debug_parallel_cycles <= 32'd0;
        end else begin
            if (flush) begin
                request_rr <= 2'd0;
                outstanding <= 4'b0000;
                request_valid_q <= 1'b0;
                debug_flushes <= debug_flushes + 32'd1;
            end else begin
                if (!request_valid_q || grant_fire) begin
                    request_valid_q <= pick_valid;
                    if (pick_valid) begin
                        request_lane_q <= pick_lane;
                        request_addr_q <= pick_addr;
                    end
                end
                if (grant_fire) begin
                    outstanding[mem_read_grant_id[1:0]] <= 1'b1;
                    request_rr <= mem_read_grant_id[1:0] + 2'd1;
                    debug_misses <= debug_misses + 32'd1;
                    debug_mem_reads <= debug_mem_reads + 32'd1;
                end
                if (response_complete) begin
                    outstanding[response_lane] <= 1'b0;
                    debug_fills <= debug_fills + 32'd1;
                end
                if (request_valid_q && !mem_read_grant)
                    debug_bank_stalls <= debug_bank_stalls + 32'd1;
                if (outstanding_count > 3'd1)
                    debug_parallel_cycles <= debug_parallel_cycles + 32'd1;
                if ({29'd0, outstanding_count} > debug_max_outstanding)
                    debug_max_outstanding <= {29'd0, outstanding_count};
            end
        end
    end

endmodule
