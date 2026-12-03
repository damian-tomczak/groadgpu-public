`timescale 1ns / 1ps

module mygpu_control_read_engine #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer BANK_COUNT = 8,
    parameter integer SPARSE_BANK_ENABLE = 0,
    parameter [2:0] SPARSE_BANK_LOGICAL = 3'd0,
    parameter [2:0] SPARSE_BANK_PHYSICAL = 3'd0
) (
    input wire clk,
    input wire resetn,

    input wire request_valid,
    output wire request_ready,
    input wire [ADDR_WIDTH-1:0] request_addr,

    output reg response_valid,
    input wire response_ready,
    output reg [DATA_WIDTH-1:0] response_data,

    output wire bank_capture,
    output wire [ADDR_WIDTH-1:0] bank_addr,
    input wire [BANK_COUNT*DATA_WIDTH-1:0] bank_data
);

    localparam [2:0] STATE_IDLE = 3'd0;
    localparam [2:0] STATE_DISPATCH = 3'd1;
    localparam [2:0] STATE_LOCAL_ADDR = 3'd2;
    localparam [2:0] STATE_LOCAL_DATA = 3'd3;
    localparam [2:0] STATE_RESPONSE_LOAD = 3'd4;
    localparam [2:0] STATE_RESPONSE = 3'd5;

    reg [2:0] state;
    reg [ADDR_WIDTH-1:0] request_addr_q;
    reg [2:0] bank_select_q;
    reg bank_select_valid_q;
    (* KEEP = "TRUE" *) reg [DATA_WIDTH-1:0] selected_data_q;

    reg [DATA_WIDTH-1:0] selected_bank_data;
    integer bank_index;

    assign request_ready = state == STATE_IDLE;
    assign bank_capture = state == STATE_DISPATCH;
    assign bank_addr = request_addr_q;

    always @* begin
        selected_bank_data = {DATA_WIDTH{1'b0}};
        for (bank_index = 0; bank_index < BANK_COUNT;
             bank_index = bank_index + 1) begin
            if (bank_select_valid_q &&
                bank_select_q == bank_index[2:0])
                selected_bank_data =
                    bank_data[bank_index*DATA_WIDTH +: DATA_WIDTH];
        end
    end

    // Each local bank captures the request address during STATE_DISPATCH and
    // registers its selected diagnostic data one cycle later. The two wait
    // states below make that fixed latency explicit. AXI control permits one
    // outstanding read, so serializing this low-bandwidth path costs no
    // application throughput and removes its READY/address fanout from the
    // rendering datapath.
    always @(posedge clk) begin
        if (!resetn) begin
            state <= STATE_IDLE;
            response_valid <= 1'b0;
            bank_select_valid_q <= 1'b0;
        end else begin
            case (state)
                STATE_IDLE: begin
                    response_valid <= 1'b0;
                    if (request_valid) begin
                        request_addr_q <= request_addr;
                        if (SPARSE_BANK_ENABLE &&
                            request_addr[10:8] == SPARSE_BANK_LOGICAL) begin
                            bank_select_q <= SPARSE_BANK_PHYSICAL;
                            bank_select_valid_q <= 1'b1;
                        end else if (SPARSE_BANK_ENABLE &&
                                     request_addr[10:8] ==
                                         SPARSE_BANK_PHYSICAL) begin
                            bank_select_q <= 3'd0;
                            bank_select_valid_q <= 1'b0;
                        end else begin
                            bank_select_q <= request_addr[10:8];
                            bank_select_valid_q <= 1'b1;
                        end
                        state <= STATE_DISPATCH;
                    end
                end
                STATE_DISPATCH:
                    state <= STATE_LOCAL_ADDR;
                STATE_LOCAL_ADDR:
                    state <= STATE_LOCAL_DATA;
                STATE_LOCAL_DATA: begin
                    selected_data_q <= selected_bank_data;
                    state <= STATE_RESPONSE_LOAD;
                end
                STATE_RESPONSE_LOAD: begin
                    response_data <= selected_data_q;
                    response_valid <= 1'b1;
                    state <= STATE_RESPONSE;
                end
                STATE_RESPONSE: begin
                    if (response_ready) begin
                        response_valid <= 1'b0;
                        state <= STATE_IDLE;
                    end
                end
                default: begin
                    response_valid <= 1'b0;
                    state <= STATE_IDLE;
                end
            endcase
        end
    end

endmodule
