`timescale 1ns / 1ps

module mygpu_async_fifo #(
    parameter integer WIDTH = 32,
    parameter integer ADDR_WIDTH = 2
) (
    input wire wr_clk,
    input wire wr_resetn,
    input wire wr_valid,
    output wire wr_ready,
    input wire [WIDTH-1:0] wr_data,

    input wire rd_clk,
    input wire rd_resetn,
    output wire rd_valid,
    input wire rd_ready,
    output wire [WIDTH-1:0] rd_data
);

    localparam integer PTR_WIDTH = ADDR_WIDTH + 1;
    localparam integer DEPTH = 1 << ADDR_WIDTH;

    // Wide CDC payloads are intentionally stored in BRAM.  Mapping them to
    // LUTRAM creates a large dual-clock routing hotspot around each consumer.
    (* ram_style = "block" *) reg [WIDTH-1:0] memory [0:DEPTH-1];

    reg [PTR_WIDTH-1:0] wr_binary;
    reg [PTR_WIDTH-1:0] wr_gray;
    reg [PTR_WIDTH-1:0] rd_binary;
    reg [PTR_WIDTH-1:0] rd_gray;

    (* ASYNC_REG = "TRUE" *) reg [PTR_WIDTH-1:0] rd_gray_wr_sync1;
    (* ASYNC_REG = "TRUE" *) reg [PTR_WIDTH-1:0] rd_gray_wr_sync2;
    (* ASYNC_REG = "TRUE" *) reg [PTR_WIDTH-1:0] wr_gray_rd_sync1;
    (* ASYNC_REG = "TRUE" *) reg [PTR_WIDTH-1:0] wr_gray_rd_sync2;

    reg [WIDTH-1:0] rd_data_q;
    reg rd_valid_q;
    reg wr_full_q;

    wire wr_fire = wr_valid && wr_ready;
    wire [PTR_WIDTH-1:0] wr_binary_next =
        wr_binary + {{(PTR_WIDTH-1){1'b0}}, wr_fire};
    wire [PTR_WIDTH-1:0] wr_gray_next =
        (wr_binary_next >> 1) ^ wr_binary_next;
    wire wr_full_next =
        wr_gray_next == {
            ~rd_gray_wr_sync2[PTR_WIDTH-1:PTR_WIDTH-2],
            rd_gray_wr_sync2[PTR_WIDTH-3:0]
        };

    wire rd_empty = rd_gray == wr_gray_rd_sync2;
    wire rd_reload = (!rd_valid_q || rd_ready) && !rd_empty;

    assign wr_ready = !wr_full_q;
    assign rd_valid = rd_valid_q;
    assign rd_data = rd_data_q;

    // Payload storage is intentionally not reset. Resetting the pointers makes
    // every old entry unreachable, while keeping reset out of the inferred
    // BRAM write-enable path avoids a high-fanout cross-device timing cone.
    always @(posedge wr_clk) begin
        if (wr_fire)
            memory[wr_binary[ADDR_WIDTH-1:0]] <= wr_data;
    end

    always @(posedge wr_clk) begin
        if (!wr_resetn) begin
            wr_binary <= {PTR_WIDTH{1'b0}};
            wr_gray <= {PTR_WIDTH{1'b0}};
            rd_gray_wr_sync1 <= {PTR_WIDTH{1'b0}};
            rd_gray_wr_sync2 <= {PTR_WIDTH{1'b0}};
            wr_full_q <= 1'b0;
        end else begin
            rd_gray_wr_sync1 <= rd_gray;
            rd_gray_wr_sync2 <= rd_gray_wr_sync1;
            if (wr_fire) begin
                wr_binary <= wr_binary_next;
                wr_gray <= wr_gray_next;
            end
            wr_full_q <= wr_full_next;
        end
    end

    // Likewise, the payload read itself may run while reset is asserted; its
    // result is ignored until rd_valid_q is set after the pointer synchronizers
    // have restarted.
    always @(posedge rd_clk)
        if (rd_reload)
            rd_data_q <= memory[rd_binary[ADDR_WIDTH-1:0]];

    always @(posedge rd_clk) begin
        if (!rd_resetn) begin
            rd_binary <= {PTR_WIDTH{1'b0}};
            rd_gray <= {PTR_WIDTH{1'b0}};
            wr_gray_rd_sync1 <= {PTR_WIDTH{1'b0}};
            wr_gray_rd_sync2 <= {PTR_WIDTH{1'b0}};
            rd_valid_q <= 1'b0;
        end else begin
            wr_gray_rd_sync1 <= wr_gray;
            wr_gray_rd_sync2 <= wr_gray_rd_sync1;

            if (rd_reload) begin
                rd_binary <= rd_binary + {{(PTR_WIDTH-1){1'b0}}, 1'b1};
                rd_gray <= ((rd_binary +
                    {{(PTR_WIDTH-1){1'b0}}, 1'b1}) >> 1) ^
                    (rd_binary + {{(PTR_WIDTH-1){1'b0}}, 1'b1});
                rd_valid_q <= 1'b1;
            end else if (rd_valid_q && rd_ready) begin
                rd_valid_q <= 1'b0;
            end
        end
    end

endmodule
