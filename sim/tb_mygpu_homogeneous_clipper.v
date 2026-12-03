`timescale 1ns / 1ps

module tb_mygpu_homogeneous_clipper;
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    reg signed [31:0] x0;
    reg signed [31:0] y0;
    reg signed [31:0] z0;
    reg signed [31:0] w0;
    reg signed [31:0] u0;
    reg signed [31:0] v0;
    reg [31:0] color0;
    reg signed [31:0] x1;
    reg signed [31:0] y1;
    reg signed [31:0] z1;
    reg signed [31:0] w1;
    reg signed [31:0] u1;
    reg signed [31:0] v1;
    reg [31:0] color1;
    reg signed [31:0] x2;
    reg signed [31:0] y2;
    reg signed [31:0] z2;
    reg signed [31:0] w2;
    reg signed [31:0] u2;
    reg signed [31:0] v2;
    reg [31:0] color2;
    reg [3:0] read_index = 4'd0;
    wire signed [31:0] out_x;
    wire signed [31:0] out_y;
    wire signed [31:0] out_z;
    wire signed [31:0] out_w;
    wire signed [31:0] out_u;
    wire signed [31:0] out_v;
    wire [31:0] out_color;
    wire [3:0] vertex_count;
    wire busy;
    wire done;
    wire error;
    wire distance_overflow_event;
    wire attribute_overflow_event;
    wire intersection_event;
    integer distance_overflow_events = 0;
    integer attribute_overflow_events = 0;
    integer intersection_events = 0;

    integer i;
    integer cycles;
    integer intersection_count;
    integer varying_count;

    always #4 clk = ~clk;

    always @(posedge clk) begin
        if (start) begin
            distance_overflow_events <= 0;
            attribute_overflow_events <= 0;
            intersection_events <= 0;
        end else begin
            if (distance_overflow_event)
                distance_overflow_events <= distance_overflow_events + 1;
            if (attribute_overflow_event)
                attribute_overflow_events <= attribute_overflow_events + 1;
            if (intersection_event)
                intersection_events <= intersection_events + 1;
        end
    end

    mygpu_homogeneous_clipper dut (
        .clk(clk), .resetn(resetn), .start(start),
        .in_x0(x0), .in_y0(y0), .in_z0(z0), .in_w0(w0),
        .in_u0(u0), .in_v0(v0), .in_color0(color0),
        .in_x1(x1), .in_y1(y1), .in_z1(z1), .in_w1(w1),
        .in_u1(u1), .in_v1(v1), .in_color1(color1),
        .in_x2(x2), .in_y2(y2), .in_z2(z2), .in_w2(w2),
        .in_u2(u2), .in_v2(v2), .in_color2(color2),
        .read_index(read_index),
        .out_x(out_x), .out_y(out_y), .out_z(out_z), .out_w(out_w),
        .out_u(out_u), .out_v(out_v), .out_color(out_color),
        .vertex_count(vertex_count), .busy(busy), .done(done),
        .error(error),
        .distance_overflow_event(distance_overflow_event),
        .attribute_overflow_event(attribute_overflow_event),
        .intersection_event(intersection_event)
    );

    task fail;
        input [255:0] message;
        begin
            $display("FAIL: %0s", message);
            $finish;
        end
    endtask

    task launch;
        begin
            @(posedge clk);
            start <= 1'b1;
            @(posedge clk);
            start <= 1'b0;
            cycles = 0;
            while (!done && cycles < 20000) begin
                @(posedge clk);
                cycles = cycles + 1;
            end
            if (!done)
                fail("clipper timeout");
            if (error)
                fail("clipper reported an error");
        end
    endtask

    task set_base_triangle;
        begin
            x0 = -32'sd32768;
            y0 = -32'sd32768;
            z0 = 32'sd0;
            w0 = 32'sd65536;
            u0 = 32'sd0;
            v0 = 32'sd0;
            color0 = 32'hffff0000;
            x1 = 32'sd32768;
            y1 = -32'sd32768;
            z1 = 32'sd0;
            w1 = 32'sd65536;
            u1 = 32'sd65535;
            v1 = 32'sd0;
            color1 = 32'hff00ff00;
            x2 = 32'sd0;
            y2 = 32'sd32768;
            z2 = 32'sd0;
            w2 = 32'sd65536;
            u2 = 32'sd32768;
            v2 = 32'sd65535;
            color2 = 32'hff0000ff;
        end
    endtask

    task select_vertex;
        input [3:0] index;
        begin
            read_index = index;
            @(posedge clk);
            #1;
        end
    endtask

    task verify_inside;
        input [3:0] expected_count;
        integer j;
        begin
            if (vertex_count !== expected_count)
                fail("unexpected clipped vertex count");
            for (j = 0; j < vertex_count; j = j + 1) begin
                select_vertex(j[3:0]);
                if (out_x < -out_w || out_x > out_w ||
                    out_y < -out_w || out_y > out_w ||
                    out_z < -out_w || out_z > out_w) begin
                    $display("clip vertex[%0d/%0d] x=%0d y=%0d z=%0d w=%0d",
                             j, vertex_count, out_x, out_y, out_z, out_w);
                    fail("output vertex remains outside clip volume");
                end
            end
        end
    endtask

    task run_single_plane;
        input [2:0] plane;
        begin
            set_base_triangle();
            case (plane)
                3'd0: x1 = -32'sd131072;
                3'd1: x1 = 32'sd131072;
                3'd2: y1 = -32'sd131072;
                3'd3: y1 = 32'sd131072;
                3'd4: z1 = -32'sd131072;
                default: z1 = 32'sd131072;
            endcase
            launch();
            verify_inside(4'd4);
            if (intersection_events != 2 || distance_overflow_events != 0 ||
                attribute_overflow_events != 0)
                fail("unexpected single-plane clip diagnostics");
        end
    endtask

    initial begin
        set_base_triangle();
        repeat (5) @(posedge clk);
        resetn <= 1'b1;
        repeat (2) @(posedge clk);

        launch();
        verify_inside(4'd3);
        if (intersection_events != 0 || distance_overflow_events != 0 ||
            attribute_overflow_events != 0)
            fail("inside triangle reported clip diagnostics");
        select_vertex(4'd0);
        if (out_x !== x0 || out_y !== y0 || out_u !== u0 ||
            out_color !== color0)
            fail("inside triangle was modified");

        for (i = 0; i < 6; i = i + 1)
            run_single_plane(i[2:0]);

        set_base_triangle();
        x1 = 32'sd131072;
        launch();
        verify_inside(4'd4);
        intersection_count = 0;
        varying_count = 0;
        for (i = 0; i < vertex_count; i = i + 1) begin
            select_vertex(i[3:0]);
            if (out_x == out_w) begin
                intersection_count = intersection_count + 1;
                if (out_u != u0 && out_u != u1 && out_u != u2 &&
                    out_color != color0 && out_color != color1 &&
                    out_color != color2)
                    varying_count = varying_count + 1;
            end
        end
        if (intersection_count != 2 || varying_count == 0)
            fail("clip intersections did not interpolate varyings");
        if (intersection_events != 2 || distance_overflow_events != 0 ||
            attribute_overflow_events != 0)
            fail("varying clip diagnostics are incorrect");

        x0 = 32'sd131072;
        x1 = 32'sd196608;
        x2 = 32'sd262144;
        launch();
        if (vertex_count !== 4'd0)
            fail("fully outside triangle was not rejected");

        $display("PASS homogeneous six-plane clipping and varying interpolation; arithmetic diagnostics pass");
        $finish;
    end
endmodule
