`timescale 1ns / 1ps

module tb_mygpu_control_regs_fault;

    localparam [27:0] FAULT_A = 28'h812_3456;
    localparam [27:0] FAULT_B = 28'h9ab_cdef;
    localparam [27:0] FAULT_C = 28'hf13_579b;
    localparam [27:0] FAULT_D = 28'hc24_68ad;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg render_start_accept = 1'b0;
    reg render_done_valid = 1'b0;
    reg control_write_busy_violation = 1'b0;
    reg render_error_event = 1'b0;
    reg [27:0] render_fault_event_data = 28'd0;
    wire render_error;
    wire [27:0] render_fault_syndrome;

    always #5 clk = ~clk;

    mygpu_control_regs dut (
        .clk(clk),
        .resetn(resetn),
        .control_write_valid(1'b0),
        .control_write_word(4'd0),
        .control_write_data(128'd0),
        .control_write_strb(16'd0),
        .render_busy(1'b0),
        .render_start_accept(render_start_accept),
        .render_done_valid(render_done_valid),
        .render_done_cycles(64'd0),
        .control_write_busy_violation(control_write_busy_violation),
        .render_error_event(render_error_event),
        .render_fault_event_data(render_fault_event_data),
        .cmd_reset_defaults_valid(1'b0),
        .cmd_clear_color_valid(1'b0),
        .cmd_clear_color(32'd0),
        .cmd_target_base_valid(1'b0),
        .cmd_target_base(64'd0),
        .cmd_triangle_count_valid(1'b0),
        .cmd_triangle_count(9'd0),
        .render_error(render_error),
        .render_fault_syndrome(render_fault_syndrome)
    );

    task fail;
        input [8*160-1:0] message;
        begin
            $display("FAIL %0s", message);
            $finish;
        end
    endtask

    task pulse_start;
        input with_error;
        input [27:0] fault;
        begin
            @(negedge clk);
            render_fault_event_data = fault;
            render_error_event = with_error;
            render_start_accept = 1'b1;
            @(negedge clk);
            render_start_accept = 1'b0;
            render_error_event = 1'b0;
        end
    endtask

    task pulse_render_error;
        input [27:0] fault;
        begin
            @(negedge clk);
            render_fault_event_data = fault;
            render_error_event = 1'b1;
            @(negedge clk);
            render_error_event = 1'b0;
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        resetn = 1'b1;

        pulse_start(1'b0, 28'd0);
        #1;
        if (render_error !== 1'b0 || render_fault_syndrome !== 28'd0)
            fail("new render did not clear prior error state");

        pulse_render_error(FAULT_A);
        #1;
        if (render_error !== 1'b1 || render_fault_syndrome !== FAULT_A)
            fail("first render fault was not captured");

        pulse_render_error(FAULT_B);
        #1;
        if (render_fault_syndrome !== FAULT_A)
            fail("later render fault overwrote first-fault evidence");

        pulse_start(1'b1, FAULT_C);
        #1;
        if (render_error !== 1'b1 || render_fault_syndrome !== FAULT_C)
            fail("fault coincident with render start was not captured");

        pulse_start(1'b0, 28'd0);
        #1;
        if (render_error !== 1'b0 || render_fault_syndrome !== 28'd0)
            fail("clean render start did not clear syndrome");

        @(negedge clk);
        render_fault_event_data = FAULT_D;
        control_write_busy_violation = 1'b1;
        @(negedge clk);
        control_write_busy_violation = 1'b0;
        #1;
        if (render_error !== 1'b1 || render_fault_syndrome !== FAULT_D)
            fail("busy-start violation did not capture syndrome");

        $display("PASS control registers retain the first fault syndrome per render");
        $finish;
    end

    initial begin
        #5000;
        fail("simulation timeout");
    end

endmodule
