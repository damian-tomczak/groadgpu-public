// Four sampled RGB taps -> bilinear RGB. Channels are unsigned Q8 code values
// (0..255*256), packed R:G:B. Coordinates/addressing belong to the frame engine.
// Rounds to nearest, ties up, separately in X and Y, like the C++ reference.
// A blocked output freezes the whole pipeline; reset discards all transactions.
module taau_bilinear #(
    parameter integer TAG_BITS = 32
) (
    input wire clk, input wire rst,
    input wire in_valid, output wire in_ready,
    input wire [47:0] in_c00, in_c10, in_c01, in_c11,
    input wire [15:0] in_fx, in_fy,
    input wire [TAG_BITS-1:0] in_tag,
    output wire out_valid, input wire out_ready,
    output wire [47:0] out_color,
    output wire [TAG_BITS-1:0] out_tag
);
    reg [3:0] valid;
    wire advance = !valid[3] || out_ready;
    assign in_ready = advance && !rst;
    assign out_valid = valid[3] && !rst;
    reg [TAG_BITS-1:0] tags [0:3];
    reg [15:0] fy1, fy2;
    assign out_tag = tags[3];
    always @(posedge clk) begin
        if (rst) begin
            valid <= 0;
        end else if (advance) begin
            valid <= {valid[2:0], in_valid};
            tags[0] <= in_tag; tags[1] <= tags[0];
            tags[2] <= tags[1]; tags[3] <= tags[2];
            fy1 <= in_fy; fy2 <= fy1;
        end
    end
    // Each channel is a scalar pipeline, not a RAM. In particular, arithmetic
    // stages must not enter Gowin's asymmetric BSRAM inference for arrays.
    genvar c;
    generate for (c=0; c<3; c=c+1) begin : channel
        reg [32:0] x0, x1;
        reg [15:0] h0, h1;
        reg [32:0] y;
        reg [15:0] result;
        assign out_color[c*16 +: 16] = result;
        always @(posedge clk) begin
            if (rst) begin
                // Payload registers retain their value; shared valid clears.
            end else if (advance) begin
                // Explicit widths retain the 65536 weight at fraction zero.
                x0 <= in_c00[c*16 +: 16] * (17'd65536 - {1'b0,in_fx})
                       + in_c10[c*16 +: 16] * {1'b0,in_fx} + 33'd32768;
                x1 <= in_c01[c*16 +: 16] * (17'd65536 - {1'b0,in_fx})
                       + in_c11[c*16 +: 16] * {1'b0,in_fx} + 33'd32768;
                h0 <= x0 >> 16;
                h1 <= x1 >> 16;
                y <= h0 * (17'd65536 - {1'b0,fy2})
                      + h1 * {1'b0,fy2} + 33'd32768;
                result <= y >> 16;
            end
        end
    end endgenerate
endmodule
