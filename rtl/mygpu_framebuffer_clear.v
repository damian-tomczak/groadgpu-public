`timescale 1ns / 1ps

module mygpu_framebuffer_clear #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer M_AXI_ID_WIDTH = 4,
    parameter integer FB_WIDTH = 1280,
    parameter integer FB_HEIGHT = 720,
    parameter integer AXI_PIXELS_PER_BEAT = 4,
    parameter integer FB_STRIDE_BYTES = 5120,
    parameter integer STRB_WIDTH = DATA_WIDTH / 8
) (
    input wire clk,
    input wire resetn,

    input wire start,
    input wire [31:0] clear_color,
    input wire [63:0] target_base_addr,
    input wire [15:0] framebuffer_width,
    input wire [15:0] framebuffer_height,
    input wire [31:0] framebuffer_stride_bytes,

    output reg busy,
    output reg done,
    output reg error,

    output wire [M_AXI_ID_WIDTH-1:0] m_axi_awid,
    output reg [ADDR_WIDTH-1:0] m_axi_awaddr,
    output wire [7:0] m_axi_awlen,
    output wire [2:0] m_axi_awsize,
    output wire [1:0] m_axi_awburst,
    output wire m_axi_awlock,
    output wire [3:0] m_axi_awcache,
    output wire [2:0] m_axi_awprot,
    output wire [3:0] m_axi_awqos,
    output reg m_axi_awvalid,
    input wire m_axi_awready,

    output wire [DATA_WIDTH-1:0] m_axi_wdata,
    output wire [STRB_WIDTH-1:0] m_axi_wstrb,
    output reg m_axi_wlast,
    output reg m_axi_wvalid,
    input wire m_axi_wready,

    input wire [1:0] m_axi_bresp,
    input wire m_axi_bvalid,
    output wire m_axi_bready,

    output reg [31:0] debug_bursts,
    output reg [31:0] debug_beats,
    output reg [31:0] debug_aw_stall_cycles,
    output reg [31:0] debug_w_stall_cycles,
    output reg [1:0] debug_last_bresp
);

    localparam [1:0] AXI_RESP_OKAY = 2'b00;
    localparam [2:0] C_IDLE = 3'd0;
    localparam [2:0] C_CONFIG = 3'd1;
    localparam [2:0] C_AW = 3'd2;
    localparam [2:0] C_W = 3'd3;
    localparam [2:0] C_WAIT_B = 3'd4;
    localparam [2:0] C_PREP_AW = 3'd5;
    localparam [2:0] C_ADDR_WAIT = 3'd6;
    reg [2:0] state;
    reg [9:0] row_index;
    reg [8:0] beat_index;
    reg [9:0] outstanding_b;
    reg [8:0] row_beats_q;
    reg [8:0] row_beats_remaining;
    reg [8:0] burst_beats_q;
    reg [9:0] framebuffer_last_row_q;
    reg [31:0] clear_color_q;
    reg [63:0] target_base_addr_q;
    reg [15:0] framebuffer_width_q;
    reg [15:0] framebuffer_height_q;
    reg [31:0] framebuffer_stride_q;
    reg [ADDR_WIDTH-1:0] row_base_addr_q;
    reg config_dimensions_invalid_q;
    reg config_stride_invalid_q;
    reg config_target_invalid_q;
    reg clear_addr_issue;
    reg clear_addr_row_advance_q;
    reg [ADDR_WIDTH-1:0] clear_addr_base;
    reg [ADDR_WIDTH-1:0] clear_addr_offset;
    wire clear_addr_valid;
    wire signed [63:0] clear_addr_result;

    wire m_axi_aw_hs = m_axi_awvalid && m_axi_awready;
    wire m_axi_w_hs = m_axi_wvalid && m_axi_wready;
    wire m_axi_b_hs = m_axi_bvalid && m_axi_bready;
    wire burst_last_beat = beat_index + 9'd1 == burst_beats_q;
    wire row_last_burst = row_beats_remaining == burst_beats_q;
    wire row_last = row_index == framebuffer_last_row_q;

    assign m_axi_awid = {M_AXI_ID_WIDTH{1'b0}};
    assign m_axi_awlen = burst_beats_q[7:0] - 8'd1;
    assign m_axi_awsize = 3'd4;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awlock = 1'b0;
    assign m_axi_awcache = 4'b0011;
    assign m_axi_awprot = 3'b000;
    assign m_axi_awqos = 4'b0000;
    assign m_axi_wdata = {AXI_PIXELS_PER_BEAT{clear_color_q}};
    assign m_axi_wstrb = {STRB_WIDTH{1'b1}};
    assign m_axi_bready = busy && outstanding_b != 10'd0;

    mygpu_s64_add_pipeline clear_awaddr_add (
        .clk(clk),
        .resetn(resetn),
        .in_valid(clear_addr_issue),
        .in_a(clear_addr_base),
        .in_b(clear_addr_offset),
        .out_valid(clear_addr_valid),
        .out_value(clear_addr_result)
    );

    function [8:0] choose_clear_burst_beats;
        input [ADDR_WIDTH-1:0] address;
        input [8:0] beats_remaining;
        reg [8:0] boundary_beats;
        begin
            boundary_beats =
                (13'd4096 - {1'b0, address[11:0]}) >> 4;
            if (beats_remaining < boundary_beats) begin
                choose_clear_burst_beats = beats_remaining;
            end else begin
                choose_clear_burst_beats = boundary_beats;
            end
        end
    endfunction

    // Busy and AXI valid state guard this configuration/address payload. Keep
    // it independent of reset and of the clear FSM's large sequential mux.
    always @(posedge clk) begin
        if (!resetn) begin
            clear_addr_issue <= 1'b0;
            clear_addr_row_advance_q <= 1'b0;
        end else begin
            clear_addr_issue <= 1'b0;
            if (state == C_IDLE && start) begin
                clear_color_q <= clear_color;
                target_base_addr_q <= target_base_addr;
                framebuffer_width_q <= framebuffer_width;
                framebuffer_height_q <= framebuffer_height;
                framebuffer_stride_q <= framebuffer_stride_bytes;
            end

            if (state == C_CONFIG &&
                !config_dimensions_invalid_q &&
                !config_stride_invalid_q &&
                !config_target_invalid_q) begin
                row_base_addr_q <= target_base_addr_q;
                m_axi_awaddr <= target_base_addr_q;
            end else if (state == C_W && m_axi_w_hs && burst_last_beat) begin
                if (row_last_burst && !row_last) begin
                    clear_addr_base <= row_base_addr_q;
                    clear_addr_offset <= framebuffer_stride_q;
                    clear_addr_row_advance_q <= 1'b1;
                    clear_addr_issue <= 1'b1;
                end else if (!row_last_burst) begin
                    clear_addr_base <= m_axi_awaddr;
                    clear_addr_offset <=
                        {{(ADDR_WIDTH-13){1'b0}},
                         burst_beats_q, 4'b0000};
                    clear_addr_row_advance_q <= 1'b0;
                    clear_addr_issue <= 1'b1;
                end
            end else if (state == C_ADDR_WAIT && clear_addr_valid) begin
                m_axi_awaddr <= clear_addr_result;
                if (clear_addr_row_advance_q)
                    row_base_addr_q <= clear_addr_result;
            end
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            state <= C_IDLE;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            row_index <= 10'd0;
            beat_index <= 9'd0;
            outstanding_b <= 10'd0;
            row_beats_q <= 9'd0;
            row_beats_remaining <= 9'd0;
            burst_beats_q <= 9'd0;
            framebuffer_last_row_q <= 10'd0;
            config_dimensions_invalid_q <= 1'b0;
            config_stride_invalid_q <= 1'b0;
            config_target_invalid_q <= 1'b0;
            m_axi_awvalid <= 1'b0;
            m_axi_wvalid <= 1'b0;
            m_axi_wlast <= 1'b0;
            debug_bursts <= 32'd0;
            debug_beats <= 32'd0;
            debug_aw_stall_cycles <= 32'd0;
            debug_w_stall_cycles <= 32'd0;
            debug_last_bresp <= AXI_RESP_OKAY;
        end else begin
            done <= 1'b0;
            case ({m_axi_aw_hs, m_axi_b_hs})
                2'b10: outstanding_b <= outstanding_b + 10'd1;
                2'b01: outstanding_b <= outstanding_b - 10'd1;
                default: outstanding_b <= outstanding_b;
            endcase

            if (m_axi_awvalid && !m_axi_awready) begin
                debug_aw_stall_cycles <= debug_aw_stall_cycles + 32'd1;
            end
            if (m_axi_wvalid && !m_axi_wready) begin
                debug_w_stall_cycles <= debug_w_stall_cycles + 32'd1;
            end
            if (m_axi_b_hs) begin
                debug_last_bresp <= m_axi_bresp;
                if (m_axi_bresp != AXI_RESP_OKAY) begin
                    error <= 1'b1;
                end
            end

            case (state)
                C_IDLE: begin
                    busy <= 1'b0;
                    outstanding_b <= 10'd0;
                    m_axi_awvalid <= 1'b0;
                    m_axi_wvalid <= 1'b0;
                    m_axi_wlast <= 1'b0;
                    if (start) begin
                        error <= 1'b0;
                        busy <= 1'b1;
                        // Collapse the wide parameter checks into registered
                        // one-bit results. C_CONFIG then drives the clear FSM
                        // from local flags instead of a wide compare/shift
                        // cone at 400 MHz.
                        config_dimensions_invalid_q <=
                            framebuffer_width == 16'd0 ||
                            framebuffer_width > FB_WIDTH ||
                            framebuffer_height == 16'd0 ||
                            framebuffer_height > FB_HEIGHT ||
                            framebuffer_width[3:0] != 4'd0 ||
                            framebuffer_height[3:0] != 4'd0;
                        config_stride_invalid_q <=
                            framebuffer_stride_bytes <
                                {14'd0, framebuffer_width, 2'b00} ||
                            framebuffer_stride_bytes > FB_STRIDE_BYTES ||
                            framebuffer_stride_bytes[5:0] != 6'd0;
                        config_target_invalid_q <=
                            target_base_addr[3:0] != 4'd0;
                        state <= C_CONFIG;
                    end
                end

                C_CONFIG: begin
                    if (config_dimensions_invalid_q ||
                        config_stride_invalid_q ||
                        config_target_invalid_q) begin
                        busy <= 1'b0;
                        error <= 1'b1;
                        done <= 1'b1;
                        state <= C_IDLE;
                    end else begin
                        row_index <= 10'd0;
                        beat_index <= 9'd0;
                        row_beats_q <= framebuffer_width_q >> 2;
                        row_beats_remaining <= framebuffer_width_q >> 2;
                        framebuffer_last_row_q <=
                            framebuffer_height_q - 16'd1;
                        debug_bursts <= 32'd0;
                        debug_beats <= 32'd0;
                        debug_aw_stall_cycles <= 32'd0;
                        debug_w_stall_cycles <= 32'd0;
                        debug_last_bresp <= AXI_RESP_OKAY;
                        m_axi_awvalid <= 1'b0;
                        state <= C_PREP_AW;
                    end
                end

                C_PREP_AW: begin
                    // Address and remaining length were registered in the
                    // preceding cycle.  Keeping the 4 KiB-boundary chooser
                    // here prevents the previous burst counter, two
                    // subtractors and the chooser from forming one 400 MHz
                    // feedback path.
                    // Native high-resolution clears contain more bursts than
                    // the response counter can hold. Reserve capacity before
                    // asserting AWVALID; once asserted, C_AW keeps it stable
                    // until acceptance regardless of later B backpressure.
                    if (outstanding_b != 10'h3ff) begin
                        burst_beats_q <= choose_clear_burst_beats(
                            m_axi_awaddr, row_beats_remaining);
                        m_axi_awvalid <= 1'b1;
                        state <= C_AW;
                    end
                end

                C_AW: begin
                    if (m_axi_aw_hs) begin
                        m_axi_awvalid <= 1'b0;
                        m_axi_wvalid <= 1'b1;
                        m_axi_wlast <= burst_beats_q == 9'd1;
                        beat_index <= 9'd0;
                        debug_bursts <= debug_bursts + 32'd1;
                        state <= C_W;
                    end
                end

                C_W: begin
                    if (m_axi_w_hs) begin
                        debug_beats <= debug_beats + 32'd1;
                        if (burst_last_beat) begin
                            m_axi_wvalid <= 1'b0;
                            m_axi_wlast <= 1'b0;
                            if (row_last_burst) begin
                                if (row_last) begin
                                    state <= C_WAIT_B;
                                end else begin
                                    row_index <= row_index + 10'd1;
                                    beat_index <= 9'd0;
                                    row_beats_remaining <= row_beats_q;
                                    state <= C_ADDR_WAIT;
                                end
                            end else begin
                                row_beats_remaining <=
                                    row_beats_remaining - burst_beats_q;
                                beat_index <= 9'd0;
                                state <= C_ADDR_WAIT;
                            end
                        end else begin
                            beat_index <= beat_index + 9'd1;
                            m_axi_wlast <= (beat_index + 9'd1) ==
                                (burst_beats_q - 9'd1);
                        end
                    end
                end

                C_WAIT_B: begin
                    // Retire from the registered response count.  Testing
                    // outstanding_b_next here put BVALID, the carry chain and
                    // the clear FSM transition on one 400 MHz path.
                    if (outstanding_b == 10'd0) begin
                        busy <= 1'b0;
                        done <= 1'b1;
                        state <= C_IDLE;
                    end
                end

                C_ADDR_WAIT: begin
                    if (clear_addr_valid)
                        state <= C_PREP_AW;
                end

                default: begin
                    state <= C_IDLE;
                    busy <= 1'b0;
                    done <= 1'b0;
                    outstanding_b <= 10'd0;
                    m_axi_awvalid <= 1'b0;
                    m_axi_wvalid <= 1'b0;
                    m_axi_wlast <= 1'b0;
                end
            endcase
        end
    end
endmodule
