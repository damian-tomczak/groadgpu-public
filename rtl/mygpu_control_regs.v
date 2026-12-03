`timescale 1ns / 1ps

module mygpu_control_regs #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer STRB_WIDTH = DATA_WIDTH / 8,
    parameter integer TRIANGLE_COUNT_WIDTH = 9,
    parameter integer VERTEX_COUNT_WIDTH = 9,
    parameter integer MAX_TRIANGLES = 256,
    parameter integer MAX_VERTICES = 256,
    parameter [31:0] DEFAULT_CLEAR = 32'hff101820,
    parameter [31:0] DEFAULT_TARGET_LO = 32'h8f000000,
    parameter [31:0] DEFAULT_TARGET_HI = 32'h00000000
) (
    input wire clk,
    input wire resetn,

    input wire control_write_valid,
    input wire [3:0] control_write_word,
    input wire [DATA_WIDTH-1:0] control_write_data,
    input wire [STRB_WIDTH-1:0] control_write_strb,

    input wire render_busy,
    input wire render_start_accept,
    input wire render_done_valid,
    input wire [63:0] render_done_cycles,
    input wire control_write_busy_violation,
    input wire render_error_event,
    input wire [27:0] render_fault_event_data,

    input wire cmd_reset_defaults_valid,
    input wire cmd_clear_color_valid,
    input wire [31:0] cmd_clear_color,
    input wire cmd_target_base_valid,
    input wire [63:0] cmd_target_base,
    input wire cmd_triangle_count_valid,
    input wire [TRIANGLE_COUNT_WIDTH-1:0] cmd_triangle_count,

    output reg [31:0] hw_clear_color,
    output reg [TRIANGLE_COUNT_WIDTH-1:0] hw_triangle_count,
    output reg [63:0] target_base_addr,
    output reg start_pending,
    output reg render_done,
    output reg render_error,
    output reg [27:0] render_fault_syndrome,
    output reg [31:0] done_seq,
    output reg [63:0] last_render_cycles,
    output reg [TRIANGLE_COUNT_WIDTH-1:0] active_triangle_count,
    output reg indexed_draw_mode,
    output reg command_buffer_mode,
    output reg [VERTEX_COUNT_WIDTH-1:0] hw_vertex_count,
    output reg [63:0] command_base_addr,
    output reg [31:0] command_size_bytes
);

    localparam [TRIANGLE_COUNT_WIDTH-1:0] MAX_TRIANGLES_COUNT = MAX_TRIANGLES;
    localparam [VERTEX_COUNT_WIDTH-1:0] MAX_VERTICES_COUNT = MAX_VERTICES;

    always @(posedge clk) begin
        if (!resetn) begin
            hw_clear_color <= DEFAULT_CLEAR;
            hw_triangle_count <= {TRIANGLE_COUNT_WIDTH{1'b0}};
            target_base_addr <= {DEFAULT_TARGET_HI, DEFAULT_TARGET_LO};
            start_pending <= 1'b0;
            render_done <= 1'b0;
            render_error <= 1'b0;
            render_fault_syndrome <= 28'd0;
            done_seq <= 32'd0;
            last_render_cycles <= 64'd0;
            active_triangle_count <= {TRIANGLE_COUNT_WIDTH{1'b0}};
            indexed_draw_mode <= 1'b0;
            command_buffer_mode <= 1'b0;
            hw_vertex_count <= {VERTEX_COUNT_WIDTH{1'b0}};
            command_base_addr <= 64'd0;
            command_size_bytes <= 32'd0;
        end else begin
            if (control_write_valid) begin
                case (control_write_word)
                    4'h0: begin
                        if (control_write_strb[0]) hw_clear_color[7:0] <= control_write_data[7:0];
                        if (control_write_strb[1]) hw_clear_color[15:8] <= control_write_data[15:8];
                        if (control_write_strb[2]) hw_clear_color[23:16] <= control_write_data[23:16];
                        if (control_write_strb[3]) hw_clear_color[31:24] <= control_write_data[31:24];
                    end
                    4'h1: begin
                        hw_triangle_count <= hw_triangle_count;
                    end
                    4'h2: begin
                        if (control_write_strb[0]) target_base_addr[7:0] <= control_write_data[7:0];
                        if (control_write_strb[1]) target_base_addr[15:8] <= control_write_data[15:8];
                        if (control_write_strb[2]) target_base_addr[23:16] <= control_write_data[23:16];
                        if (control_write_strb[3]) target_base_addr[31:24] <= control_write_data[31:24];
                    end
                    4'h3: begin
                        if (control_write_strb[0]) target_base_addr[39:32] <= control_write_data[7:0];
                        if (control_write_strb[1]) target_base_addr[47:40] <= control_write_data[15:8];
                        if (control_write_strb[2]) target_base_addr[55:48] <= control_write_data[23:16];
                        if (control_write_strb[3]) target_base_addr[63:56] <= control_write_data[31:24];
                    end
                    4'h4: begin
                        if (control_write_strb[0] && control_write_data[0]) begin
                            if (render_busy || start_pending) begin
                                render_error <= 1'b1;
                            end else begin
                                start_pending <= 1'b1;
                                render_done <= 1'b0;
                                render_error <= 1'b0;
                            end
                        end
                    end
                    4'ha: begin
                        if (control_write_strb[0]) begin
                            indexed_draw_mode <= 1'b0;
                            command_buffer_mode <=
                                control_write_data[1:0] == 2'b10;
                        end
                    end
                    4'hb: begin
                        hw_vertex_count <= hw_vertex_count;
                    end
                    4'hc: begin
                        if (control_write_strb[0]) command_base_addr[7:0] <= control_write_data[7:0];
                        if (control_write_strb[1]) command_base_addr[15:8] <= control_write_data[15:8];
                        if (control_write_strb[2]) command_base_addr[23:16] <= control_write_data[23:16];
                        if (control_write_strb[3]) command_base_addr[31:24] <= control_write_data[31:24];
                    end
                    4'hd: begin
                        if (control_write_strb[0]) command_base_addr[39:32] <= control_write_data[7:0];
                        if (control_write_strb[1]) command_base_addr[47:40] <= control_write_data[15:8];
                        if (control_write_strb[2]) command_base_addr[55:48] <= control_write_data[23:16];
                        if (control_write_strb[3]) command_base_addr[63:56] <= control_write_data[31:24];
                    end
                    4'he: begin
                        if (control_write_strb[0]) command_size_bytes[7:0] <= control_write_data[7:0];
                        if (control_write_strb[1]) command_size_bytes[15:8] <= control_write_data[15:8];
                        if (control_write_strb[2]) command_size_bytes[23:16] <= control_write_data[23:16];
                        if (control_write_strb[3]) command_size_bytes[31:24] <= control_write_data[31:24];
                    end
                    default: begin
                    end
                endcase
            end

            if (render_start_accept) begin
                start_pending <= 1'b0;
                render_done <= 1'b0;
                render_error <= render_error_event;
                render_fault_syndrome <= 28'd0;
                active_triangle_count <= {TRIANGLE_COUNT_WIDTH{1'b0}};
            end

            if (control_write_busy_violation || render_error_event) begin
                render_error <= 1'b1;
                if (!render_fault_syndrome[27] || render_start_accept)
                    render_fault_syndrome <= render_fault_event_data;
            end

            if (cmd_reset_defaults_valid) begin
                hw_clear_color <= DEFAULT_CLEAR;
                target_base_addr <= {DEFAULT_TARGET_HI, DEFAULT_TARGET_LO};
            end

            if (cmd_clear_color_valid) begin
                hw_clear_color <= cmd_clear_color;
            end

            if (cmd_target_base_valid) begin
                target_base_addr <= cmd_target_base;
            end

            if (cmd_triangle_count_valid) begin
                active_triangle_count <= cmd_triangle_count;
                hw_triangle_count <= cmd_triangle_count;
            end

            if (render_done_valid) begin
                render_done <= 1'b1;
                last_render_cycles <= render_done_cycles;
                done_seq <= done_seq + 32'd1;
            end
        end
    end

endmodule
