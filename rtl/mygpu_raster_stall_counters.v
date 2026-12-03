`timescale 1ns / 1ps

module mygpu_raster_stall_counters (
    input wire clk,
    input wire resetn,
    input wire frame_start,

    input wire [3:0] perspective_req_valid,
    input wire [3:0] perspective_req_ready,
    input wire [3:0] perspective_rsp_valid,
    input wire [3:0] texture_req_valid,
    input wire [3:0] texture_req_ready,
    input wire [3:0] texture_rsp_valid,
    input wire [3:0] setup_req_valid,
    input wire [3:0] setup_req_grant,
    input wire [3:0] setup_rsp_valid,
    input wire [3:0] setup_rsp_last,

    output reg [31:0] perspective_requests,
    output reg [31:0] perspective_req_stall_cycles,
    output reg [31:0] perspective_rsp_wait_cycles,
    output reg [31:0] texture_requests,
    output reg [31:0] texture_req_stall_cycles,
    output reg [31:0] texture_rsp_wait_cycles,
    output reg [31:0] setup_req_stall_cycles,
    output reg [31:0] setup_rsp_wait_cycles
);

    reg [3:0] perspective_pending;
    reg [3:0] texture_pending;
    reg [3:0] setup_pending;
    reg [3:0] perspective_accept_events;
    reg [3:0] perspective_stall_events;
    reg [3:0] texture_accept_events;
    reg [3:0] texture_stall_events;
    reg [3:0] setup_stall_events;
    reg [2:0] perspective_accept_count;
    reg [2:0] perspective_stall_count;
    reg [2:0] perspective_wait_count;
    reg [2:0] texture_accept_count;
    reg [2:0] texture_stall_count;
    reg [2:0] texture_wait_count;
    reg [2:0] setup_stall_count;
    reg [2:0] setup_wait_count;

    wire [3:0] perspective_accept =
        perspective_req_valid & perspective_req_ready;
    wire [3:0] texture_accept = texture_req_valid & texture_req_ready;
    wire [3:0] setup_accept = setup_req_valid & setup_req_grant;
    wire [3:0] setup_complete = setup_rsp_valid & setup_rsp_last;

    function [2:0] popcount4;
        input [3:0] value;
        begin
            popcount4 = {2'd0, value[0]} + {2'd0, value[1]} +
                {2'd0, value[2]} + {2'd0, value[3]};
        end
    endfunction

    always @(posedge clk) begin
        if (!resetn) begin
            perspective_pending <= 4'd0;
            texture_pending <= 4'd0;
            setup_pending <= 4'd0;
            perspective_accept_events <= 4'd0;
            perspective_stall_events <= 4'd0;
            texture_accept_events <= 4'd0;
            texture_stall_events <= 4'd0;
            setup_stall_events <= 4'd0;
            perspective_accept_count <= 3'd0;
            perspective_stall_count <= 3'd0;
            perspective_wait_count <= 3'd0;
            texture_accept_count <= 3'd0;
            texture_stall_count <= 3'd0;
            texture_wait_count <= 3'd0;
            setup_stall_count <= 3'd0;
            setup_wait_count <= 3'd0;
            perspective_requests <= 32'd0;
            perspective_req_stall_cycles <= 32'd0;
            perspective_rsp_wait_cycles <= 32'd0;
            texture_requests <= 32'd0;
            texture_req_stall_cycles <= 32'd0;
            texture_rsp_wait_cycles <= 32'd0;
            setup_req_stall_cycles <= 32'd0;
            setup_rsp_wait_cycles <= 32'd0;
        end else begin
            // Capture producer events before the popcount. This keeps lane
            // arbitration and pointer signals out of the counter timing cone.
            perspective_accept_events <= perspective_accept;
            perspective_stall_events <=
                perspective_req_valid & ~perspective_req_ready;
            texture_accept_events <= texture_accept;
            texture_stall_events <=
                texture_req_valid & ~texture_req_ready;
            setup_stall_events <= setup_req_valid & ~setup_req_grant;

            perspective_accept_count <=
                popcount4(perspective_accept_events);
            perspective_stall_count <= popcount4(perspective_stall_events);
            perspective_wait_count <= popcount4(perspective_pending);
            texture_accept_count <= popcount4(texture_accept_events);
            texture_stall_count <= popcount4(texture_stall_events);
            texture_wait_count <= popcount4(texture_pending);
            setup_stall_count <= popcount4(setup_stall_events);
            setup_wait_count <= popcount4(setup_pending);

            if (frame_start) begin
                perspective_pending <= 4'd0;
                texture_pending <= 4'd0;
                setup_pending <= 4'd0;
            end else begin
                perspective_pending <=
                    (perspective_pending | perspective_accept) &
                    ~perspective_rsp_valid;
                texture_pending <=
                    (texture_pending | texture_accept) &
                    ~texture_rsp_valid;
                setup_pending <=
                    (setup_pending | setup_accept) & ~setup_complete;
            end

            perspective_requests <= perspective_requests +
                {29'd0, perspective_accept_count};
            perspective_req_stall_cycles <=
                perspective_req_stall_cycles +
                {29'd0, perspective_stall_count};
            perspective_rsp_wait_cycles <=
                perspective_rsp_wait_cycles +
                {29'd0, perspective_wait_count};
            texture_requests <= texture_requests +
                {29'd0, texture_accept_count};
            texture_req_stall_cycles <= texture_req_stall_cycles +
                {29'd0, texture_stall_count};
            texture_rsp_wait_cycles <= texture_rsp_wait_cycles +
                {29'd0, texture_wait_count};
            setup_req_stall_cycles <= setup_req_stall_cycles +
                {29'd0, setup_stall_count};
            setup_rsp_wait_cycles <= setup_rsp_wait_cycles +
                {29'd0, setup_wait_count};
        end
    end

endmodule
