`timescale 1ns / 1ps

// Passive, lane-local writeback observation. No output controls rendering or AXI.
// PXP1 reuses the fragment-probe register transport, not its legacy field meaning.
module mygpu_pixel_write_probe (
    input wire clk, resetn, clear,
    input wire tile_start, tile_done, tile_error,
    input wire enable,
    input wire [10:0] x,
    input wire [9:0] y,
    input wire [6:0] tile_col,
    input wire [5:0] tile_row,
    input wire [31:0] tile_index, sequence_id,
    output reg active,
    output reg [1:0] bank,
    output reg [5:0] bank_addr,
    input wire rop_valid,
    input wire [31:0] rop_triangle, rop_color, rop_depth,
    input wire [511:0] rop_details,
    input wire store_valid,
    input wire [127:0] store_data,
    input wire flush_capture,
    input wire [7:0] flush_index,
    input wire [127:0] flush_data,
    input wire [3:0] flush_valid_mask,
    input wire awvalid, awready,
    input wire [63:0] awaddr,
    input wire wvalid, wready,
    input wire [127:0] wdata,
    input wire [15:0] wstrb,
    output reg result_valid,
    output wire [703:0] result_data,
    output reg [511:0] result_details
);
    reg [7:0] pixel_index;
    reg [31:0] xy_q, tile_q, sequence_q;
    reg rop_seen, store_seen, flush_seen, flush_valid_q, axi_seen;
    reg complete_q, error_q;
    reg [31:0] rop_triangle_q, rop_color_q, rop_depth_q;
    reg [127:0] store_q;
    reg [31:0] flush_color_q, axi_color_q;
    reg [63:0] row_addr_q, pixel_row_addr_q;
    reg [7:0] beat_q, pixel_beat_q;
    reg [3:0] strobe_q;
    wire [1:0] word_index = pixel_index[1:0];
    wire pixel_beat = flush_index[7:2] == pixel_index[7:2];
    wire [31:0] status = 32'h8000_0001 |
        {14'd0, complete_q, 7'd0, bank, error_q, store_q[112],
         axi_seen, flush_valid_q, flush_seen, store_seen, rop_seen, 1'b0};

    // Word 14 has no normal MMIO transport; keep it unused. Word 15 identifies
    // the format independently of the rasterizer build/version number.
    assign result_data = {
        128'd0, sequence_q, tile_q, 32'h5058_5031, 32'd0,
        store_q[127:96], store_q[63:32], rop_depth_q,
        {8'd0, pixel_beat_q, 6'd0, word_index, 4'd0, strobe_q},
        pixel_row_addr_q[63:32], pixel_row_addr_q[31:0],
        axi_color_q, flush_color_q, store_q[31:0], rop_color_q,
        xy_q, store_q[95:64], rop_triangle_q, status
    };

    always @(posedge clk) begin
        result_valid <= 1'b0;
        if (!resetn || clear) begin
            result_details <= 512'd0;
            active <= 1'b0;
            bank <= 2'd0;
            bank_addr <= 6'd0;
            pixel_index <= 8'd0;
            xy_q <= 0; tile_q <= 0; sequence_q <= 0;
            rop_seen <= 0; store_seen <= 0; flush_seen <= 0;
            flush_valid_q <= 0; axi_seen <= 0;
            complete_q <= 0; error_q <= 0;
            rop_triangle_q <= 0; rop_color_q <= 0; rop_depth_q <= 0;
            store_q <= 0; flush_color_q <= 0; axi_color_q <= 0;
            row_addr_q <= 0; pixel_row_addr_q <= 0;
            beat_q <= 0; pixel_beat_q <= 0; strobe_q <= 0;
        end else if (tile_start) begin
            active <= enable && tile_col == x[10:4] && tile_row == y[9:4];
            if (enable && tile_col == x[10:4] && tile_row == y[9:4]) begin
                result_details <= 512'd0;
                bank <= {y[0], x[0]};
                bank_addr <= {y[3:1], x[3:1]};
                pixel_index <= {y[3:0], x[3:0]};
                xy_q <= {6'd0, y, 5'd0, x};
                tile_q <= tile_index;
                sequence_q <= sequence_id;
                rop_seen <= 0; store_seen <= 0; flush_seen <= 0;
                flush_valid_q <= 0; axi_seen <= 0;
                complete_q <= 0; error_q <= 0;
                rop_triangle_q <= 0; rop_color_q <= 0; rop_depth_q <= 0;
                store_q <= 0; flush_color_q <= 0; axi_color_q <= 0;
                row_addr_q <= 0; pixel_row_addr_q <= 0;
                beat_q <= 0; pixel_beat_q <= 0; strobe_q <= 0;
            end
        end else if (active) begin
            if (rop_valid) begin
                result_details <= rop_details;
                rop_seen <= 1'b1;
                rop_triangle_q <= rop_triangle;
                rop_color_q <= rop_color;
                rop_depth_q <= rop_depth;
            end
            if (store_valid) begin
                store_seen <= 1'b1;
                store_q <= store_data;
            end
            if (flush_capture && pixel_beat) begin
                flush_seen <= 1'b1;
                flush_valid_q <= flush_valid_mask[word_index];
                flush_color_q <= flush_data[word_index * 32 +: 32];
            end
            if (awvalid && awready) begin
                row_addr_q <= awaddr;
                beat_q <= 0;
            end
            if (wvalid && wready) begin
                beat_q <= beat_q + 1'b1;
                if (pixel_beat) begin
                    axi_seen <= 1'b1;
                    axi_color_q <= wdata[word_index * 32 +: 32];
                    strobe_q <= wstrb[word_index * 4 +: 4];
                    pixel_row_addr_q <= row_addr_q;
                    pixel_beat_q <= beat_q;
                end
            end
            // The writer's done token follows all B responses, so all stage
            // records are drained before publishing this coherent snapshot.
            if (tile_done || tile_error) begin
                active <= 1'b0;
                complete_q <= tile_done;
                error_q <= tile_error;
                result_valid <= 1'b1;
            end
        end
    end
endmodule

// Read-only ROP token observer. Queue errors invalidate evidence rather than
// backpressuring rendering. Registered output aligns with write_watch_valid.
module mygpu_rop_input_observer (
    input wire clk, resetn, flush,
    input wire in_valid,
    input wire [511:0] in_data,
    input wire out_valid,
    output reg [511:0] out_data
);
    reg [511:0] payload [0:31];
    reg [4:0] wr_ptr, rd_ptr;
    reg [5:0] count;
    reg fault;
    wire underflow = out_valid && count == 0;
    wire overflow = in_valid && count == 32 && !out_valid;
    wire [511:0] head = payload[rd_ptr];
    always @(posedge clk) begin
        if (!resetn || flush) begin
            wr_ptr <= 0;
            rd_ptr <= 0;
            count <= 0;
            fault <= 0;
            out_data <= 0;
        end else begin
            if (underflow || overflow) fault <= 1;
            if (in_valid && !overflow) begin
                payload[wr_ptr] <= in_data;
                wr_ptr <= wr_ptr + 1'b1;
            end
            if (out_valid && !underflow) rd_ptr <= rd_ptr + 1'b1;
            case ({in_valid && !overflow, out_valid && !underflow})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
            endcase
            if (out_valid) begin
                if (fault || underflow || overflow)
                    out_data <= {448'd0, 32'd4, 32'h50494e31};
                else
                    out_data <= head;
            end
        end
    end
endmodule
