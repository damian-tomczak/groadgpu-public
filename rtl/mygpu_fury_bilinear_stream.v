`timescale 1ns / 1ps

// Streaming bilinear filter. H is rounded/clamped by the existing color
// lerps before V consumes it. Three independent arithmetic units admit one
// bilinear sample per clock. Nearest preserves the old one-edge result token
// (two edges to the parent context write) and does not enter the lerps.
module mygpu_fury_bilinear_stream (
    input wire clk,
    input wire resetn,
    input wire flush,
    input wire in_valid,
    output wire in_ready,
    input wire in_linear,
    input wire [1:0] in_slot,
    input wire [1:0] in_pixel,
    input wire [7:0] in_frac_x,
    input wire [7:0] in_frac_y,
    input wire [31:0] in_tap0,
    input wire [31:0] in_tap1,
    input wire [31:0] in_tap2,
    input wire [31:0] in_tap3,
    output reg nearest_valid,
    output reg [1:0] nearest_slot,
    output reg [1:0] nearest_pixel,
    output reg [31:0] nearest_texel,
    output reg linear_valid,
    output reg [1:0] linear_slot,
    output reg [1:0] linear_pixel,
    output reg [31:0] linear_texel,
    output wire horizontal_active,
    output wire vertical_active,
    output wire any_active
);
    // mygpu_color_lerp_pipeline has seven registered stages, including its
    // input and output edges. Keep tags beside those exact arithmetic stages.
    localparam integer LERP_STAGES = 7;
    wire math_resetn = resetn && !flush;
    reg ingress_valid;
    reg ingress_linear;
    reg [1:0] ingress_slot;
    reg [1:0] ingress_pixel;
    reg [7:0] ingress_frac_x;
    reg [7:0] ingress_frac_y;
    reg [31:0] ingress_tap0;
    reg [31:0] ingress_tap1;
    reg [31:0] ingress_tap2;
    reg [31:0] ingress_tap3;
    reg [LERP_STAGES-1:0] horizontal_valid;
    reg [11:0] horizontal_tag [0:LERP_STAGES-1];
    reg [LERP_STAGES-1:0] vertical_valid;
    reg [3:0] vertical_tag [0:LERP_STAGES-1];
    wire horizontal_math_valid0;
    wire horizontal_math_valid1;
    wire [31:0] horizontal_texel0;
    wire [31:0] horizontal_texel1;
    wire vertical_math_valid;
    wire [31:0] vertical_texel;
    wire horizontal_issue = ingress_valid && ingress_linear;
    wire vertical_issue = horizontal_math_valid0 && horizontal_math_valid1;

    // A nearest accepted at edge N emits its result after edge N+1. A V
    // result due then is visible at its penultimate metadata stage before N.
    // Delaying that handoff by one edge avoids losing either result at the
    // parent's single commit port. A continuous bilinear stream never stalls.
    assign in_ready = math_resetn &&
        (in_linear || !vertical_valid[LERP_STAGES-2]);
    assign horizontal_active = |horizontal_valid || horizontal_issue;
    assign vertical_active = |vertical_valid || linear_valid;
    assign any_active = ingress_valid || horizontal_active ||
        vertical_active || nearest_valid;

    mygpu_color_lerp_pipeline horizontal0 (
        .clk(clk), .resetn(math_resetn), .in_valid(horizontal_issue),
        .in_color_a(ingress_tap0), .in_color_b(ingress_tap1),
        .in_fraction(ingress_frac_x), .out_valid(horizontal_math_valid0),
        .out_color(horizontal_texel0)
    );
    mygpu_color_lerp_pipeline horizontal1 (
        .clk(clk), .resetn(math_resetn), .in_valid(horizontal_issue),
        .in_color_a(ingress_tap2), .in_color_b(ingress_tap3),
        .in_fraction(ingress_frac_x), .out_valid(horizontal_math_valid1),
        .out_color(horizontal_texel1)
    );
    mygpu_color_lerp_pipeline vertical (
        .clk(clk), .resetn(math_resetn), .in_valid(vertical_issue),
        .in_color_a(horizontal_texel0), .in_color_b(horizontal_texel1),
        .in_fraction(horizontal_tag[LERP_STAGES-1][7:0]),
        .out_valid(vertical_math_valid), .out_color(vertical_texel)
    );

    integer stage;
    always @(posedge clk) begin
        // Payload registers need no reset. Valid cancellation owns all stages.
        if (in_valid && in_ready) begin
            ingress_linear <= in_linear;
            ingress_slot <= in_slot;
            ingress_pixel <= in_pixel;
            ingress_frac_x <= in_frac_x;
            ingress_frac_y <= in_frac_y;
            ingress_tap0 <= in_tap0;
            ingress_tap1 <= in_tap1;
            ingress_tap2 <= in_tap2;
            ingress_tap3 <= in_tap3;
        end
        if (horizontal_issue)
            horizontal_tag[0] <= {
                ingress_slot, ingress_pixel, ingress_frac_y};
        if (vertical_issue)
            vertical_tag[0] <= horizontal_tag[LERP_STAGES-1][11:8];
        for (stage = 1; stage < LERP_STAGES; stage = stage + 1) begin
            if (horizontal_valid[stage-1])
                horizontal_tag[stage] <= horizontal_tag[stage-1];
            if (vertical_valid[stage-1])
                vertical_tag[stage] <= vertical_tag[stage-1];
        end
        if (ingress_valid && !ingress_linear) begin
            nearest_slot <= ingress_slot;
            nearest_pixel <= ingress_pixel;
            nearest_texel <= ingress_tap0;
        end
        if (vertical_math_valid) begin
            linear_slot <= vertical_tag[LERP_STAGES-1][3:2];
            linear_pixel <= vertical_tag[LERP_STAGES-1][1:0];
            linear_texel <= vertical_texel;
        end
        if (!math_resetn) begin
            ingress_valid <= 1'b0;
            horizontal_valid <= {LERP_STAGES{1'b0}};
            vertical_valid <= {LERP_STAGES{1'b0}};
            nearest_valid <= 1'b0;
            linear_valid <= 1'b0;
        end else begin
            ingress_valid <= in_valid && in_ready;
            horizontal_valid <= {horizontal_valid[LERP_STAGES-2:0],
                                 horizontal_issue};
            vertical_valid <= {vertical_valid[LERP_STAGES-2:0],
                               vertical_issue};
            nearest_valid <= ingress_valid && !ingress_linear;
            linear_valid <= vertical_math_valid;
        end
    end

`ifndef SYNTHESIS
    always @(posedge clk) begin
        if (math_resetn) begin
            if (horizontal_math_valid0 !== horizontal_valid[LERP_STAGES-1] ||
                horizontal_math_valid1 !== horizontal_valid[LERP_STAGES-1] ||
                vertical_math_valid !== vertical_valid[LERP_STAGES-1])
                $fatal(1, "Fury stream arithmetic/tag latency mismatch");
            if (nearest_valid && linear_valid)
                $fatal(1, "Fury stream nearest/linear commit collision");
        end
    end
`endif
endmodule
