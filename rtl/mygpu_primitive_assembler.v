`timescale 1ns / 1ps

module mygpu_primitive_assembler (
    input wire [31:0] topology,
    input wire [31:0] first_vertex,
    input wire [31:0] vertex_count,
    input wire [31:0] triangle_index,
    output reg [31:0] triangle_count,
    output reg triangle_valid,
    output reg [31:0] i0,
    output reg [31:0] i1,
    output reg [31:0] i2
);

    localparam [31:0] TOPOLOGY_TRIANGLES = 32'd0;
    localparam [31:0] TOPOLOGY_QUADS = 32'd1;
    localparam [31:0] TOPOLOGY_TRIANGLE_STRIP = 32'd2;
    localparam [31:0] TOPOLOGY_TRIANGLE_FAN = 32'd3;
    localparam [31:0] TOPOLOGY_POLYGON = 32'd4;

    reg [31:0] base;

    always @* begin
        triangle_count = 32'd0;
        triangle_valid = 1'b0;
        i0 = 32'd0;
        i1 = 32'd0;
        i2 = 32'd0;
        base = 32'd0;

        case (topology)
            TOPOLOGY_TRIANGLES: begin
                triangle_count = vertex_count / 32'd3;
                base = first_vertex + triangle_index * 32'd3;
                i0 = base;
                i1 = base + 32'd1;
                i2 = base + 32'd2;
            end

            TOPOLOGY_QUADS: begin
                triangle_count = (vertex_count / 32'd4) * 32'd2;
                base = first_vertex + (triangle_index >> 1) * 32'd4;
                i0 = base;
                if (triangle_index[0]) begin
                    i1 = base + 32'd2;
                    i2 = base + 32'd3;
                end else begin
                    i1 = base + 32'd1;
                    i2 = base + 32'd2;
                end
            end

            TOPOLOGY_TRIANGLE_STRIP: begin
                triangle_count = vertex_count >= 32'd3 ?
                    vertex_count - 32'd2 : 32'd0;
                base = first_vertex + triangle_index;
                if (triangle_index[0]) begin
                    i0 = base + 32'd1;
                    i1 = base;
                end else begin
                    i0 = base;
                    i1 = base + 32'd1;
                end
                i2 = base + 32'd2;
            end

            TOPOLOGY_TRIANGLE_FAN,
            TOPOLOGY_POLYGON: begin
                triangle_count = vertex_count >= 32'd3 ?
                    vertex_count - 32'd2 : 32'd0;
                i0 = first_vertex;
                i1 = first_vertex + triangle_index + 32'd1;
                i2 = first_vertex + triangle_index + 32'd2;
            end

            default: begin
                triangle_count = 32'd0;
            end
        endcase

        triangle_valid = triangle_index < triangle_count;
    end

endmodule
