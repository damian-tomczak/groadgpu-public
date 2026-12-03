`timescale 1ns / 1ps

module mygpu_vram_present_blit #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer M_AXI_ID_WIDTH = 4,
    parameter integer MAX_SOURCE_WIDTH = 640,
    parameter integer MAX_SOURCE_HEIGHT = 360,
    parameter integer MAX_DESTINATION_WIDTH = 1280,
    parameter integer MAX_DESTINATION_HEIGHT = 720,
    parameter integer BURST_BEATS = 32,
    // Elaboration-time copy policy. The legacy path doubles both axes;
    // native render targets use 1 and leave window scaling to the host.
    parameter integer SCALE_FACTOR = 2
) (
    input wire clk,
    input wire resetn,
    input wire start,
    input wire [ADDR_WIDTH-1:0] source_base_addr,
    input wire [15:0] source_width,
    input wire [15:0] source_height,
    input wire [31:0] source_stride_bytes,
    input wire [ADDR_WIDTH-1:0] destination_base_addr,
    input wire [15:0] destination_width,
    input wire [15:0] destination_height,
    input wire [31:0] destination_stride_bytes,
    output reg busy,
    output reg done,
    output reg error,

    output wire [M_AXI_ID_WIDTH-1:0] m_axi_arid,
    output wire [ADDR_WIDTH-1:0] m_axi_araddr,
    output wire [7:0] m_axi_arlen,
    output wire [2:0] m_axi_arsize,
    output wire [1:0] m_axi_arburst,
    output wire m_axi_arlock,
    output wire [3:0] m_axi_arcache,
    output wire [2:0] m_axi_arprot,
    output wire [3:0] m_axi_arqos,
    output wire m_axi_arvalid,
    input wire m_axi_arready,
    input wire [M_AXI_ID_WIDTH-1:0] m_axi_rid,
    input wire [DATA_WIDTH-1:0] m_axi_rdata,
    input wire [1:0] m_axi_rresp,
    input wire m_axi_rlast,
    input wire m_axi_rvalid,
    output wire m_axi_rready,

    output wire [M_AXI_ID_WIDTH-1:0] m_axi_awid,
    output wire [ADDR_WIDTH-1:0] m_axi_awaddr,
    output wire [7:0] m_axi_awlen,
    output wire [2:0] m_axi_awsize,
    output wire [1:0] m_axi_awburst,
    output wire m_axi_awlock,
    output wire [3:0] m_axi_awcache,
    output wire [2:0] m_axi_awprot,
    output wire [3:0] m_axi_awqos,
    output wire m_axi_awvalid,
    input wire m_axi_awready,
    output wire [DATA_WIDTH-1:0] m_axi_wdata,
    output wire [(DATA_WIDTH/8)-1:0] m_axi_wstrb,
    output wire m_axi_wlast,
    output wire m_axi_wvalid,
    input wire m_axi_wready,
    input wire [1:0] m_axi_bresp,
    input wire m_axi_bvalid,
    output wire m_axi_bready
);

    localparam [3:0] ST_IDLE = 4'd0;
    localparam [3:0] ST_PREPARE = 4'd1;
    localparam [3:0] ST_PREPARE_MIN0 = 4'd2;
    localparam [3:0] ST_PREPARE_MIN1 = 4'd3;
    localparam [3:0] ST_READ_ADDR = 4'd4;
    localparam [3:0] ST_READ_DATA = 4'd5;
    localparam [3:0] ST_WRITE_ADDR = 4'd6;
    localparam [3:0] ST_WRITE_DATA = 4'd7;
    localparam [3:0] ST_WRITE_RESP = 4'd8;
    localparam [3:0] ST_FLUSH_ADDR = 4'd9;
    localparam [3:0] ST_FLUSH_DATA = 4'd10;
    localparam [3:0] ST_ROW_ADVANCE = 4'd11;
    localparam [3:0] ST_VALIDATE = 4'd12;
    localparam [3:0] ST_ADDR_UPDATE = 4'd13;

    localparam [1:0] ADDR_UPDATE_COPY_ROW1 = 2'd0;
    localparam [1:0] ADDR_UPDATE_NEXT_ROW = 2'd1;
    localparam [1:0] ADDR_UPDATE_NEXT_CHUNK = 2'd2;

    localparam [1:0] AXI_RESP_OKAY = 2'b00;
    localparam integer STRB_WIDTH = DATA_WIDTH / 8;
    localparam integer SCALE_SHIFT = SCALE_FACTOR == 2 ? 1 : 0;

    reg [3:0] state;
    reg [ADDR_WIDTH-1:0] source_row_addr;
    reg [ADDR_WIDTH-1:0] source_chunk_addr;
    reg [ADDR_WIDTH-1:0] destination_row0_addr;
    reg [ADDR_WIDTH-1:0] destination_row0_chunk_addr;
    reg [ADDR_WIDTH-1:0] destination_chunk_addr;
    reg [15:0] row_index;
    reg [15:0] source_beats_remaining;
    reg [7:0] source_burst_beats;
    reg [8:0] destination_burst_beats;
    reg [8:0] prepare_remaining_beats;
    reg [8:0] prepare_source_boundary_beats;
    reg [8:0] prepare_destination0_boundary_beats;
    reg [8:0] prepare_destination1_boundary_beats;
    reg [8:0] prepare_candidate_beats;
    reg [8:0] prepare_destination_candidate_beats;
    reg chunk_finishes_row_q;
    reg row_is_last_q;
    reg [7:0] read_accept_index;
    reg read_response_valid_q;
    reg [7:0] read_response_index_q;
    reg [DATA_WIDTH-1:0] read_response_data_q;
    reg [1:0] read_response_resp_q;
    reg read_response_last_q;
    reg read_response_last_expected_q;
    reg [8:0] write_index;
    reg write_row_copy;
    reg read_response_error;
    reg addr_update_issue;
    reg [1:0] addr_update_kind;
    reg [ADDR_WIDTH-1:0] source_addr_update_base;
    reg [ADDR_WIDTH-1:0] source_addr_update_offset;
    reg [ADDR_WIDTH-1:0] destination_addr_update_base;
    reg [ADDR_WIDTH-1:0] destination_addr_update_offset;
    wire source_addr_update_valid;
    wire destination_addr_update_valid;
    wire signed [63:0] source_addr_update_result;
    wire signed [63:0] destination_addr_update_result;
    (* ram_style = "block" *) reg [DATA_WIDTH-1:0]
        burst_buffer [0:BURST_BEATS-1];

    wire read_handshake = m_axi_rvalid && m_axi_rready;
    wire write_handshake = m_axi_wvalid && m_axi_wready;
    wire read_last_expected =
        read_accept_index + 8'd1 == source_burst_beats;
    wire write_last = write_index + 9'd1 == destination_burst_beats;
    wire [8:0] selected_prepare_beats =
        prepare_destination_candidate_beats < prepare_candidate_beats ?
            prepare_destination_candidate_beats : prepare_candidate_beats;
    wire [31:0] source_burst_bytes =
        {20'd0, source_burst_beats, 4'b0000};
    wire [7:0] source_data_index = SCALE_FACTOR == 2 ?
        write_index[8:1] : write_index[7:0];
    wire [DATA_WIDTH-1:0] source_write_data =
        burst_buffer[source_data_index];
    wire [DATA_WIDTH-1:0] expanded_write_data = write_index[0] ?
        {source_write_data[127:96], source_write_data[127:96],
         source_write_data[95:64], source_write_data[95:64]} :
        {source_write_data[63:32], source_write_data[63:32],
         source_write_data[31:0], source_write_data[31:0]};
    // Only the low 12 address bits are needed for the 4 KiB boundary test.
    // Computing the full second-row address here needlessly put a 64-bit
    // adder in the prepare-state control cone.
    wire [11:0] destination_second_row_chunk_low =
        destination_row0_chunk_addr[11:0] +
        destination_stride_bytes[11:0];
    wire unused_read_id = ^m_axi_rid;

    mygpu_s64_add_pipeline source_addr_update_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(addr_update_issue),
        .in_a(source_addr_update_base),
        .in_b(source_addr_update_offset),
        .out_valid(source_addr_update_valid),
        .out_value(source_addr_update_result)
    );

    mygpu_s64_add_pipeline destination_addr_update_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(addr_update_issue),
        .in_a(destination_addr_update_base),
        .in_b(destination_addr_update_offset),
        .out_valid(destination_addr_update_valid),
        .out_value(destination_addr_update_result)
    );

    assign m_axi_arid = {M_AXI_ID_WIDTH{1'b0}};
    assign m_axi_araddr = state == ST_FLUSH_ADDR ?
        destination_chunk_addr : source_chunk_addr;
    assign m_axi_arlen = state == ST_FLUSH_ADDR ?
        8'd0 : source_burst_beats - 8'd1;
    assign m_axi_arsize = 3'd4;
    assign m_axi_arburst = 2'b01;
    assign m_axi_arlock = 1'b0;
    assign m_axi_arcache = 4'b0011;
    assign m_axi_arprot = 3'b000;
    assign m_axi_arqos = 4'b0000;
    assign m_axi_arvalid = state == ST_READ_ADDR ||
        state == ST_FLUSH_ADDR;
    assign m_axi_rready = state == ST_READ_DATA ||
        state == ST_FLUSH_DATA;

    assign m_axi_awid = {M_AXI_ID_WIDTH{1'b0}};
    assign m_axi_awaddr = destination_chunk_addr;
    assign m_axi_awlen = destination_burst_beats[7:0] - 8'd1;
    assign m_axi_awsize = 3'd4;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awlock = 1'b0;
    assign m_axi_awcache = 4'b0011;
    assign m_axi_awprot = 3'b000;
    assign m_axi_awqos = 4'b0000;
    assign m_axi_awvalid = state == ST_WRITE_ADDR;
    assign m_axi_wdata = SCALE_FACTOR == 2 ?
        expanded_write_data : source_write_data;
    assign m_axi_wstrb = {STRB_WIDTH{1'b1}};
    assign m_axi_wlast = write_last;
    assign m_axi_wvalid = state == ST_WRITE_DATA;
    assign m_axi_bready = state == ST_WRITE_RESP;

    // Register accepted read responses before they reach the wide burst
    // buffer. The stage accepts one beat per cycle, while isolating AXI
    // RVALID and the external response bus from the local storage controls.
    always @(posedge clk) begin
        if (!resetn) begin
            read_accept_index <= 8'd0;
            read_response_valid_q <= 1'b0;
        end else begin
            read_response_valid_q <=
                state == ST_READ_DATA && read_handshake;

            if (state == ST_PREPARE) begin
                read_accept_index <= 8'd0;
            end else if (state == ST_READ_DATA && read_handshake) begin
                read_response_index_q <= read_accept_index;
                read_response_data_q <= m_axi_rdata;
                read_response_resp_q <= m_axi_rresp;
                read_response_last_q <= m_axi_rlast;
                read_response_last_expected_q <= read_last_expected;
                if (!read_last_expected)
                    read_accept_index <= read_accept_index + 8'd1;
            end
        end
    end

    always @(posedge clk) begin
        if (read_response_valid_q && state == ST_READ_DATA)
            burst_buffer[read_response_index_q] <= read_response_data_q;
    end

    always @(posedge clk) begin
        if (!resetn) begin
            state <= ST_IDLE;
            source_row_addr <= {ADDR_WIDTH{1'b0}};
            source_chunk_addr <= {ADDR_WIDTH{1'b0}};
            destination_row0_addr <= {ADDR_WIDTH{1'b0}};
            destination_row0_chunk_addr <= {ADDR_WIDTH{1'b0}};
            destination_chunk_addr <= {ADDR_WIDTH{1'b0}};
            row_index <= 16'd0;
            source_beats_remaining <= 16'd0;
            source_burst_beats <= 8'd0;
            destination_burst_beats <= 9'd0;
            prepare_remaining_beats <= 9'd0;
            prepare_source_boundary_beats <= 9'd0;
            prepare_destination0_boundary_beats <= 9'd0;
            prepare_destination1_boundary_beats <= 9'd0;
            prepare_candidate_beats <= 9'd0;
            prepare_destination_candidate_beats <= 9'd0;
            chunk_finishes_row_q <= 1'b0;
            row_is_last_q <= 1'b0;
            write_index <= 9'd0;
            write_row_copy <= 1'b0;
            read_response_error <= 1'b0;
            addr_update_issue <= 1'b0;
            addr_update_kind <= ADDR_UPDATE_COPY_ROW1;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
        end else begin
            done <= 1'b0;
            addr_update_issue <= 1'b0;
            case (state)
                ST_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        error <= 1'b0;
                        source_row_addr <= source_base_addr;
                        source_chunk_addr <= source_base_addr;
                        destination_row0_addr <= destination_base_addr;
                        destination_row0_chunk_addr <= destination_base_addr;
                        destination_chunk_addr <= destination_base_addr;
                        row_index <= 16'd0;
                        write_row_copy <= 1'b0;
                        busy <= 1'b1;
                        state <= ST_VALIDATE;
                    end
                end

                ST_VALIDATE: begin
                    if ((SCALE_FACTOR != 1 && SCALE_FACTOR != 2) ||
                        source_width == 0 || source_height == 0 ||
                        source_width > MAX_SOURCE_WIDTH ||
                        source_height > MAX_SOURCE_HEIGHT ||
                        destination_width != ({1'b0, source_width} << SCALE_SHIFT) ||
                        destination_height != ({1'b0, source_height} << SCALE_SHIFT) ||
                        destination_width > MAX_DESTINATION_WIDTH ||
                        destination_height > MAX_DESTINATION_HEIGHT ||
                        source_width[1:0] != 2'b00 ||
                        source_stride_bytes < {14'd0, source_width, 2'b00} ||
                        destination_stride_bytes <
                            {14'd0, destination_width, 2'b00} ||
                        source_stride_bytes[3:0] != 4'd0 ||
                        destination_stride_bytes[3:0] != 4'd0 ||
                        source_base_addr[3:0] != 4'd0 ||
                        destination_base_addr[3:0] != 4'd0 ||
                        source_base_addr[ADDR_WIDTH-1] ||
                        destination_base_addr[ADDR_WIDTH-1]) begin
                        error <= 1'b1;
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= ST_IDLE;
                    end else begin
                        source_beats_remaining <= source_width >> 2;
                        state <= ST_PREPARE;
                    end
                end

                ST_PREPARE: begin
                    if (source_beats_remaining < BURST_BEATS)
                        prepare_remaining_beats <= source_beats_remaining;
                    else
                        prepare_remaining_beats <= BURST_BEATS;
                    prepare_source_boundary_beats <=
                        (13'd4096 - {1'b0, source_chunk_addr[11:0]}) >> 4;
                    prepare_destination0_boundary_beats <=
                        ((13'd4096 - {1'b0, destination_chunk_addr[11:0]})
                         >> 4) >> SCALE_SHIFT;
                    prepare_destination1_boundary_beats <=
                        ((13'd4096 - {1'b0,
                            destination_second_row_chunk_low})
                         >> 4) >> SCALE_SHIFT;
                    read_response_error <= 1'b0;
                    row_is_last_q <= row_index + 16'd1 == source_height;
                    state <= ST_PREPARE_MIN0;
                end

                ST_PREPARE_MIN0: begin
                    prepare_candidate_beats <=
                        prepare_source_boundary_beats <
                                prepare_remaining_beats ?
                            prepare_source_boundary_beats :
                            prepare_remaining_beats;
                    prepare_destination_candidate_beats <=
                        SCALE_FACTOR == 1 ? prepare_destination0_boundary_beats :
                        prepare_destination0_boundary_beats <
                                prepare_destination1_boundary_beats ?
                            prepare_destination0_boundary_beats :
                            prepare_destination1_boundary_beats;
                    state <= ST_PREPARE_MIN1;
                end

                ST_PREPARE_MIN1: begin
                    if (prepare_candidate_beats == 0 ||
                        prepare_destination_candidate_beats == 0) begin
                        error <= 1'b1;
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= ST_IDLE;
                    end else begin
                        source_burst_beats <= selected_prepare_beats[7:0];
                        destination_burst_beats <=
                            selected_prepare_beats << SCALE_SHIFT;
                        chunk_finishes_row_q <=
                            source_beats_remaining ==
                                {{7{1'b0}}, selected_prepare_beats};
                        state <= ST_READ_ADDR;
                    end
                end

                ST_READ_ADDR: begin
                    if (m_axi_arready)
                        state <= ST_READ_DATA;
                end

                ST_READ_DATA: begin
                    if (read_response_valid_q) begin
                        if (read_response_resp_q != AXI_RESP_OKAY)
                            read_response_error <= 1'b1;
                        if (read_response_last_q !=
                            read_response_last_expected_q) begin
                            error <= 1'b1;
                            busy <= 1'b0;
                            done <= 1'b1;
                            state <= ST_IDLE;
                        end else if (read_response_last_expected_q) begin
                            if (read_response_error ||
                                read_response_resp_q != AXI_RESP_OKAY) begin
                                error <= 1'b1;
                                busy <= 1'b0;
                                done <= 1'b1;
                                state <= ST_IDLE;
                            end else begin
                                write_index <= 9'd0;
                                write_row_copy <= 1'b0;
                                state <= ST_WRITE_ADDR;
                            end
                        end
                    end
                end

                ST_WRITE_ADDR: begin
                    if (m_axi_awready)
                        state <= ST_WRITE_DATA;
                end

                ST_WRITE_DATA: begin
                    if (write_handshake) begin
                        if (write_last)
                            state <= ST_WRITE_RESP;
                        else
                            write_index <= write_index + 9'd1;
                    end
                end

                ST_WRITE_RESP: begin
                    if (m_axi_bvalid) begin
                        if (m_axi_bresp != AXI_RESP_OKAY) begin
                            error <= 1'b1;
                            busy <= 1'b0;
                            done <= 1'b1;
                            state <= ST_IDLE;
                        end else if (SCALE_FACTOR == 2 && !write_row_copy) begin
                            write_row_copy <= 1'b1;
                            write_index <= 9'd0;
                            source_addr_update_base <=
                                {ADDR_WIDTH{1'b0}};
                            source_addr_update_offset <=
                                {ADDR_WIDTH{1'b0}};
                            destination_addr_update_base <=
                                destination_row0_chunk_addr;
                            destination_addr_update_offset <=
                                destination_stride_bytes;
                            addr_update_kind <= ADDR_UPDATE_COPY_ROW1;
                            addr_update_issue <= 1'b1;
                            state <= ST_ADDR_UPDATE;
                        end else if (chunk_finishes_row_q) begin
                            if (row_is_last_q) begin
                                state <= ST_FLUSH_ADDR;
                            end else begin
                                row_index <= row_index + 16'd1;
                                source_addr_update_base <= source_row_addr;
                                source_addr_update_offset <=
                                    source_stride_bytes;
                                destination_addr_update_base <=
                                    destination_row0_addr;
                                destination_addr_update_offset <=
                                    destination_stride_bytes << SCALE_SHIFT;
                                addr_update_kind <= ADDR_UPDATE_NEXT_ROW;
                                addr_update_issue <= 1'b1;
                                source_beats_remaining <= source_width >> 2;
                                write_row_copy <= 1'b0;
                                state <= ST_ADDR_UPDATE;
                            end
                        end else begin
                            source_addr_update_base <= source_chunk_addr;
                            source_addr_update_offset <= source_burst_bytes;
                            destination_addr_update_base <=
                                destination_row0_chunk_addr;
                            destination_addr_update_offset <=
                                source_burst_bytes << SCALE_SHIFT;
                            addr_update_kind <= ADDR_UPDATE_NEXT_CHUNK;
                            addr_update_issue <= 1'b1;
                            source_beats_remaining <=
                                source_beats_remaining - source_burst_beats;
                            write_row_copy <= 1'b0;
                            state <= ST_ADDR_UPDATE;
                        end
                    end
                end

                ST_ADDR_UPDATE: begin
                    if (source_addr_update_valid &&
                        destination_addr_update_valid) begin
                        case (addr_update_kind)
                            ADDR_UPDATE_COPY_ROW1: begin
                                destination_chunk_addr <=
                                    destination_addr_update_result;
                                state <= ST_WRITE_ADDR;
                            end
                            ADDR_UPDATE_NEXT_ROW: begin
                                source_row_addr <=
                                    source_addr_update_result;
                                destination_row0_addr <=
                                    destination_addr_update_result;
                                state <= ST_ROW_ADVANCE;
                            end
                            default: begin
                                source_chunk_addr <=
                                    source_addr_update_result;
                                destination_row0_chunk_addr <=
                                    destination_addr_update_result;
                                destination_chunk_addr <=
                                    destination_addr_update_result;
                                state <= ST_PREPARE;
                            end
                        endcase
                    end
                end

                ST_ROW_ADVANCE: begin
                    source_chunk_addr <= source_row_addr;
                    destination_row0_chunk_addr <= destination_row0_addr;
                    destination_chunk_addr <= destination_row0_addr;
                    state <= ST_PREPARE;
                end

                ST_FLUSH_ADDR: begin
                    if (m_axi_arready)
                        state <= ST_FLUSH_DATA;
                end

                ST_FLUSH_DATA: begin
                    if (read_handshake) begin
                        if (m_axi_rresp != AXI_RESP_OKAY || !m_axi_rlast)
                            error <= 1'b1;
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= ST_IDLE;
                    end
                end

                default: begin
                    error <= 1'b1;
                    busy <= 1'b0;
                    done <= 1'b1;
                    state <= ST_IDLE;
                end
            endcase
        end
    end

endmodule
