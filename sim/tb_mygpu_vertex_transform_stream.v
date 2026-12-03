`timescale 1ns / 1ps

module tb_mygpu_vertex_transform_stream;
    localparam integer VERTEX_COUNT = 12;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg in_valid = 1'b0;
    wire in_ready;
    reg [31:0] in_tag = 32'd0;
    reg signed [31:0] in_u = 32'sd0;
    reg signed [31:0] in_v = 32'sd0;
    reg [31:0] in_color = 32'ha000_0000;
    reg [31:0] in_flags = 32'h5000_0000;
    reg [511:0] identity_mvp = 512'd0;
    wire out_valid;
    reg out_ready = 1'b1;
    wire [31:0] out_tag;
    wire [31:0] out_color;
    wire [31:0] out_flags;
    wire signed [31:0] out_source_u;
    wire signed [31:0] out_source_v;
    wire signed [15:0] out_screen_x;
    wire signed [15:0] out_screen_y;
    wire signed [31:0] out_screen_z;
    wire [5:0] out_clip_outcode;
    wire signed [31:0] out_inv_w;
    wire signed [31:0] out_u_over_w;
    wire signed [31:0] out_v_over_w;
    wire out_error;

    integer cycles = 0;
    integer accepted = 0;
    integer received = 0;
    integer previous_accept_cycle = -1;
    integer accept_interval;
    reg stall_exercised = 1'b0;
    reg [3:0] stall_cycles = 4'd0;
    reg stalled_valid = 1'b0;
    reg [326:0] stalled_payload = 327'd0;

    wire [326:0] out_payload = {
        out_tag,
        out_color,
        out_flags,
        out_source_u,
        out_source_v,
        out_screen_x,
        out_screen_y,
        out_screen_z,
        out_clip_outcode,
        out_inv_w,
        out_u_over_w,
        out_v_over_w,
        out_error
    };

    always #4 clk = ~clk;

    mygpu_vertex_transform_compact_stream dut (
        .clk(clk),
        .resetn(resetn),
        .in_valid(in_valid),
        .in_ready(in_ready),
        .in_tag(in_tag),
        .in_x_q16_16(32'sd0),
        .in_y_q16_16(32'sd0),
        .in_z_q16_16(32'sd0),
        .in_u_q17_15(in_u),
        .in_v_q17_15(in_v),
        .in_color(in_color),
        .in_flags(in_flags),
        .in_mvp_q16_16(identity_mvp),
        .in_viewport_x(32'sd0),
        .in_viewport_y(32'sd0),
        .in_viewport_width(32'sd100),
        .in_viewport_height(32'sd100),
        .in_depth_range_near_q16_16(32'sd0),
        .in_depth_range_far_q16_16(32'sd65536),
        .out_valid(out_valid),
        .out_ready(out_ready),
        .out_tag(out_tag),
        .out_color(out_color),
        .out_flags(out_flags),
        .out_source_u(out_source_u),
        .out_source_v(out_source_v),
        .out_screen_x(out_screen_x),
        .out_screen_y(out_screen_y),
        .out_screen_z(out_screen_z),
        .out_clip_outcode(out_clip_outcode),
        .out_clip_x(),
        .out_clip_y(),
        .out_clip_z(),
        .out_clip_w(),
        .out_inv_w(out_inv_w),
        .out_u_over_w(out_u_over_w),
        .out_v_over_w(out_v_over_w),
        .out_error(out_error),
        .out_clip_coord_saturation_event(),
        .out_uv_saturation_event()
    );

    always @(posedge clk) begin
        if (!resetn) begin
            out_ready <= 1'b1;
            stall_exercised <= 1'b0;
            stall_cycles <= 4'd0;
            stalled_valid <= 1'b0;
        end else begin
            cycles = cycles + 1;

            if (!stall_exercised && out_valid && out_ready && received == 2) begin
                out_ready <= 1'b0;
                stall_cycles <= 4'd8;
                stall_exercised <= 1'b1;
            end else if (!out_ready) begin
                if (stall_cycles == 4'd1) begin
                    out_ready <= 1'b1;
                    stall_cycles <= 4'd0;
                end else begin
                    stall_cycles <= stall_cycles - 4'd1;
                end
            end

            if (stalled_valid && out_payload !== stalled_payload) begin
                $display("FAIL vertex pipeline changed output under backpressure");
                $finish;
            end
            stalled_valid <= out_valid && !out_ready;
            if (out_valid && !out_ready)
                stalled_payload <= out_payload;

            if (in_valid && in_ready) begin
                if (previous_accept_cycle >= 0) begin
                    accept_interval = cycles - previous_accept_cycle;
                    if (accept_interval != 6) begin
                        $display("FAIL vertex pipeline II=%0d at vertex %0d",
                                 accept_interval, accepted);
                        $finish;
                    end
                end
                previous_accept_cycle = cycles;
                accepted = accepted + 1;
                in_tag <= accepted;
                in_u <= accepted * 32'sd256;
                in_v <= -accepted * 32'sd128;
                in_color <= 32'ha000_0000 | accepted;
                in_flags <= 32'h5000_0000 | accepted;
                if (accepted == VERTEX_COUNT)
                    in_valid <= 1'b0;
            end

            if (out_valid && out_ready) begin
                if (out_error ||
                    out_tag !== received ||
                    out_color !== (32'ha000_0000 | received) ||
                    out_flags !== (32'h5000_0000 | received) ||
                    out_source_u !== received * 32'sd256 ||
                    out_source_v !== -received * 32'sd128 ||
                    out_screen_x !== 16'sd800 ||
                    out_screen_y !== 16'sd800 ||
                    out_screen_z !== 32'sd8388608 ||
                    out_clip_outcode !== 6'd0 ||
                    out_inv_w !== 32'sd65536 ||
                    out_u_over_w !== received * 32'sd256 ||
                    out_v_over_w !== -received * 32'sd128) begin
                    $display("FAIL vertex pipeline output tag=%0d expected=%0d screen=%0d,%0d,%0d invw=%0d uv=%0d,%0d",
                             out_tag, received,
                             out_screen_x, out_screen_y, out_screen_z,
                             out_inv_w, out_u_over_w, out_v_over_w);
                    $finish;
                end
                received = received + 1;
            end

            if (cycles > 500) begin
                $display("FAIL vertex pipeline timeout accepted=%0d received=%0d",
                         accepted, received);
                $finish;
            end
        end
    end

    initial begin
        identity_mvp[0 * 32 +: 32] = 32'sd65536;
        identity_mvp[5 * 32 +: 32] = 32'sd65536;
        identity_mvp[10 * 32 +: 32] = 32'sd65536;
        identity_mvp[15 * 32 +: 32] = 32'sd65536;

        repeat (5) @(posedge clk);
        resetn <= 1'b1;
        repeat (2) @(posedge clk);
        in_valid <= 1'b1;

        wait (received == VERTEX_COUNT);
        @(posedge clk);
        if (!stall_exercised) begin
            $display("FAIL vertex pipeline backpressure was not exercised");
            $finish;
        end
        $display("PASS compact pipelined vertex transform accepts one vertex every six cycles");
        $finish;
    end

endmodule
