`timescale 1ns / 1ps

// Operational registers and a single-pixel probe. Performance-counter
// producers remain disconnected and removable during synthesis.
module mygpu_control_read_mux #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter [ADDR_WIDTH-1:0] CONTROL_OFFSET = 64'h00ff_0000,
    parameter [ADDR_WIDTH-1:0] CONTROL_ALIAS = 64'h0001_0000,
    parameter [31:0] RASTER_MAGIC = 32'h47505535,
    parameter [31:0] RASTER_VERSION = 32'h0000_0000,
    parameter integer RASTER_LANES = 1,
    parameter integer GPU_CLOCK_HZ = 125000000,
    parameter integer TMU_CLOCK_HZ = 150000000,
    parameter integer FURY_PROFILE = 0,
    parameter integer BANKED_READ = 0,
    parameter integer BANK_INDEX = 0,
    parameter integer BANK_ADDRESS = BANK_INDEX,
    parameter integer FRAGMENT_PROBE_ENABLE = 1,
    parameter integer GEOMETRY_TRACE_ENABLE = 1
) (
    input wire clk,
    input wire resetn,
    input wire capture,
    input wire [ADDR_WIDTH-1:0] addr,
    input wire [127:0] vertex_light_readback,
    input wire start_pending,
    input wire render_error,
    input wire render_done,
    input wire render_busy,
    input wire [27:0] render_fault_syndrome,
    input wire [31:0] done_seq,
    input wire command_buffer_mode,
    input wire [31:0] geometry_output_vertex_count,
    input wire [31:0] geometry_output_triangle_count,
    input wire geometry_trace_enable,
    input wire [31:0] fragment_probe_config,
    input wire [31:0] fragment_probe_status,
    input wire [511:0] fragment_probe_details,
    input wire [31:0] fragment_probe_triangle,
    input wire [31:0] fragment_probe_u_over_w,
    input wire [31:0] fragment_probe_v_over_w,
    input wire [31:0] fragment_probe_inv_w,
    input wire [31:0] fragment_probe_u,
    input wire [31:0] fragment_probe_v,
    input wire [31:0] fragment_probe_texel,
    input wire [31:0] fragment_probe_primary,
    input wire [31:0] fragment_probe_destination,
    input wire [31:0] fragment_probe_final,
    input wire [31:0] fragment_probe_depth,
    input wire [31:0] fragment_probe_texture_debug,
    input wire [31:0] fragment_probe_reject_status,
    input wire [31:0] fragment_probe_reject_triangle,
    input wire [31:0] fragment_probe_reject_pipeline_state,
    input wire [31:0] fragment_probe_reject_incoming_depth,
    input wire [31:0] fragment_probe_reject_stored_depth,
    input wire [31:0] fragment_probe_pipeline_state,
    input wire [31:0] fragment_probe_texture_index,
    input wire [31:0] fragment_probe_u_dx,
    input wire [31:0] fragment_probe_u_dy,
    input wire [31:0] fragment_probe_u_c,
    input wire [31:0] fragment_probe_v_dx,
    input wire [31:0] fragment_probe_v_dy,
    input wire [31:0] fragment_probe_v_c,
    output reg [DATA_WIDTH-1:0] read_data
);

    wire [ADDR_WIDTH-1:0] local_addr;
    wire control_hit;
    localparam [2:0] BANK_SELECT = BANK_ADDRESS;
    reg [7:0] word_addr_q;
    reg control_hit_q;
    reg address_valid_q;
    reg [DATA_WIDTH-1:0] read_data_comb;
    wire capture_selected = capture &&
        (!BANKED_READ || local_addr[10:8] == BANK_SELECT);
    wire [7:0] mux_word_addr = BANKED_READ ?
        {1'b0, BANK_SELECT, word_addr_q[3:0]} : word_addr_q;
    wire [31:0] status_word = {
        render_fault_syndrome,
        start_pending,
        render_error,
        render_done,
        render_busy
    };

    mygpu_control_addr_decode #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .CONTROL_OFFSET(CONTROL_OFFSET),
        .CONTROL_ALIAS(CONTROL_ALIAS)
    ) addr_decode (
        .addr(addr),
        .local_addr(local_addr),
        .control_hit(control_hit)
    );

    always @* begin
        read_data_comb = {DATA_WIDTH{1'b0}};

        if (control_hit_q && (!BANKED_READ || !word_addr_q[7])) begin
            case (mux_word_addr)
                8'h05: begin
                    read_data_comb[31:0] = RASTER_MAGIC;
                    read_data_comb[63:32] = RASTER_VERSION;
                end
                8'h06: begin
                    read_data_comb[31:0] = status_word;
                    read_data_comb[63:32] = done_seq;
                end
                8'h07: read_data_comb[31:0] = done_seq;
                // CLK1: physical frequencies, independent of the RTL profile.
                8'h08: read_data_comb = {32'h434c4b31,
                    31'd0, FURY_PROFILE != 0, TMU_CLOCK_HZ, GPU_CLOCK_HZ};
                8'h09: read_data_comb[31:0] = RASTER_VERSION;
                8'h0a: read_data_comb[31:0] =
                    command_buffer_mode ? 32'd2 : 32'd0;
                8'h1e: read_data_comb[31:0] = RASTER_LANES;
                8'h1f: read_data_comb = vertex_light_readback;
                8'h51: read_data_comb[127:96] =
                    geometry_output_vertex_count;
                8'h52: begin
                    read_data_comb[31:0] =
                        geometry_output_triangle_count;
                    read_data_comb[63:32] =
                        {31'd0, GEOMETRY_TRACE_ENABLE != 0 && geometry_trace_enable};
                    // 0x528: pixel probe, geometry trace, passive ROP inputs.
                    read_data_comb[95:64] =
                        {29'd0, FRAGMENT_PROBE_ENABLE != 0, GEOMETRY_TRACE_ENABLE != 0,
                         FRAGMENT_PROBE_ENABLE != 0};
                end
                8'h53: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb[31:0] = fragment_probe_config;
                8'h54: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb = {fragment_probe_v_over_w,
                        fragment_probe_u_over_w, fragment_probe_triangle,
                        fragment_probe_status};
                8'h55: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb = {fragment_probe_texel, fragment_probe_v,
                        fragment_probe_u, fragment_probe_inv_w};
                8'h56: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb = {fragment_probe_depth, fragment_probe_final,
                        fragment_probe_destination, fragment_probe_primary};
                8'h57: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb[31:0] = fragment_probe_texture_debug;
                8'h58: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb = {fragment_probe_reject_incoming_depth,
                        fragment_probe_reject_pipeline_state,
                        fragment_probe_reject_triangle,
                        fragment_probe_reject_status};
                8'h59: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb = {fragment_probe_u_dx,
                        fragment_probe_texture_index, fragment_probe_pipeline_state,
                        fragment_probe_reject_stored_depth};
                8'h5a: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb = {fragment_probe_v_dy, fragment_probe_v_dx,
                        fragment_probe_u_c, fragment_probe_u_dy};
                8'h5b: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb[31:0] = fragment_probe_v_c;
                8'h5c: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb = fragment_probe_details[127:0];
                8'h5d: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb = fragment_probe_details[255:128];
                8'h5e: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb = fragment_probe_details[383:256];
                8'h5f: if (FRAGMENT_PROBE_ENABLE != 0)
                    read_data_comb = fragment_probe_details[511:384];
                default: read_data_comb = {DATA_WIDTH{1'b0}};
            endcase
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            address_valid_q <= 1'b0;
        end else begin
            address_valid_q <= capture_selected;
            if (capture_selected) begin
                word_addr_q <= local_addr[11:4];
                control_hit_q <= control_hit;
            end
            if (address_valid_q)
                read_data <= read_data_comb;
        end
    end

endmodule
