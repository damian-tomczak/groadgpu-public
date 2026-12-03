`timescale 1ns / 1ps

module tb_mygpu_control_read_mux_nodebug #(
    parameter integer PROBE_ENABLE = 1
);

    localparam integer ADDR_WIDTH = 64;
    localparam integer DATA_WIDTH = 128;
    localparam integer BANK_COUNT = 3;
    localparam [ADDR_WIDTH-1:0] CONTROL_OFFSET = 64'h00ff_0000;
    localparam [31:0] RASTER_MAGIC = 32'h4750_5535;
    localparam [31:0] RASTER_VERSION = 32'h000f_0096;
    localparam [27:0] FAULT_SYNDROME = 28'hd2a_69b5;
    localparam [31:0] GEOMETRY_VERTEX_COUNT = 32'h1357_9bdf;
    localparam [31:0] GEOMETRY_TRIANGLE_COUNT = 32'h2468_ace0;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg request_valid = 1'b0;
    wire request_ready;
    reg [ADDR_WIDTH-1:0] request_addr = {ADDR_WIDTH{1'b0}};
    wire response_valid;
    reg response_ready = 1'b0;
    wire [DATA_WIDTH-1:0] response_data;
    wire bank_capture;
    wire [ADDR_WIDTH-1:0] bank_addr;
    wire [BANK_COUNT*DATA_WIDTH-1:0] bank_data;

    always #5 clk = ~clk;

    mygpu_control_read_engine #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .BANK_COUNT(BANK_COUNT),
        .SPARSE_BANK_ENABLE(1),
        .SPARSE_BANK_LOGICAL(3'd5),
        .SPARSE_BANK_PHYSICAL(3'd2)
    ) engine (
        .clk(clk),
        .resetn(resetn),
        .request_valid(request_valid),
        .request_ready(request_ready),
        .request_addr(request_addr),
        .response_valid(response_valid),
        .response_ready(response_ready),
        .response_data(response_data),
        .bank_capture(bank_capture),
        .bank_addr(bank_addr),
        .bank_data(bank_data)
    );

    genvar bank;
    generate
    for (bank = 0; bank < BANK_COUNT; bank = bank + 1) begin : banks
        mygpu_control_read_mux #(
            .ADDR_WIDTH(ADDR_WIDTH),
            .DATA_WIDTH(DATA_WIDTH),
            .CONTROL_OFFSET(CONTROL_OFFSET),
            .RASTER_MAGIC(RASTER_MAGIC),
            .RASTER_VERSION(RASTER_VERSION),
            .RASTER_LANES(4),
            .BANKED_READ(1),
            .BANK_INDEX(bank),
            .BANK_ADDRESS(bank == 2 ? 5 : bank),
            .FRAGMENT_PROBE_ENABLE(PROBE_ENABLE),
            .GEOMETRY_TRACE_ENABLE(PROBE_ENABLE)
        ) mux (
            .clk(clk),
            .resetn(resetn),
            .capture(bank_capture),
            .addr(bank_addr),
            .vertex_light_readback(128'h01234567_89abcdef_fedcba98_4c495431),
            .start_pending(1'b1),
            .render_error(1'b0),
            .render_done(1'b1),
            .render_busy(1'b0),
            .render_fault_syndrome(FAULT_SYNDROME),
            .done_seq(32'h1234_5678),
            .command_buffer_mode(1'b1),
            .geometry_output_vertex_count(GEOMETRY_VERTEX_COUNT),
            .geometry_output_triangle_count(GEOMETRY_TRIANGLE_COUNT),
            .geometry_trace_enable(1'b1),
            .fragment_probe_config(32'h80ae0143),
            .fragment_probe_status(32'ha0000001),
            .fragment_probe_details({256'd0,128'h5678,128'h1234}),
            .fragment_probe_triangle(32'ha0000002),
            .fragment_probe_u_over_w(32'ha0000003),
            .fragment_probe_v_over_w(32'ha0000004),
            .fragment_probe_inv_w(32'ha0000005),
            .fragment_probe_u(32'ha0000006),
            .fragment_probe_v(32'ha0000007),
            .fragment_probe_texel(32'ha0000008),
            .fragment_probe_primary(32'ha0000009),
            .fragment_probe_destination(32'ha000000a),
            .fragment_probe_final(32'ha000000b),
            .fragment_probe_depth(32'ha000000c),
            .fragment_probe_texture_debug(32'ha000000d),
            .fragment_probe_reject_status(32'ha000000e),
            .fragment_probe_reject_triangle(32'ha000000f),
            .fragment_probe_reject_pipeline_state(32'ha0000010),
            .fragment_probe_reject_incoming_depth(32'ha0000011),
            .fragment_probe_reject_stored_depth(32'ha0000012),
            .fragment_probe_pipeline_state(32'ha0000013),
            .fragment_probe_texture_index(32'ha0000014),
            .fragment_probe_u_dx(32'ha0000015),
            .fragment_probe_u_dy(32'ha0000016),
            .fragment_probe_u_c(32'ha0000017),
            .fragment_probe_v_dx(32'ha0000018),
            .fragment_probe_v_dy(32'ha0000019),
            .fragment_probe_v_c(32'ha000001a),
            .read_data(bank_data[bank*DATA_WIDTH +: DATA_WIDTH])
        );
    end
    endgenerate

    task fail;
        input [8*160-1:0] message;
        begin
            $display("FAIL %0s", message);
            $finish;
        end
    endtask

    task issue_and_check;
        input [11:0] offset;
        input [DATA_WIDTH-1:0] expected;
        integer wait_cycles;
        begin
            while (!request_ready)
                @(posedge clk);
            request_addr <= CONTROL_OFFSET + offset;
            request_valid <= 1'b1;
            @(posedge clk);
            request_valid <= 1'b0;

            wait_cycles = 0;
            while (!response_valid && wait_cycles < 16) begin
                @(posedge clk);
                #1;
                wait_cycles = wait_cycles + 1;
            end
            if (!response_valid)
                fail("control read response timed out");
            if (response_data !== expected)
                fail("control read returned unexpected data");

            repeat (3) begin
                @(posedge clk);
                #1;
                if (!response_valid || response_data !== expected)
                    fail("control response changed under backpressure");
            end

            response_ready <= 1'b1;
            @(posedge clk);
            response_ready <= 1'b0;
            @(posedge clk);
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        resetn <= 1'b1;
        @(posedge clk);

        issue_and_check(12'h050,
            {64'd0, RASTER_VERSION, RASTER_MAGIC});
        issue_and_check(12'h060,
            {64'd0, 32'h1234_5678, FAULT_SYNDROME, 4'b1010});
        issue_and_check(12'h090,
            {96'd0, RASTER_VERSION});
        issue_and_check(12'h0a0,
            {96'd0, 32'd2});
        issue_and_check(12'h1e0,
            {96'd0, 32'd4});
        issue_and_check(12'h1f0, 128'h01234567_89abcdef_fedcba98_4c495431);
        issue_and_check(12'h9f0, 128'd0);
        issue_and_check(12'h51c,
            {GEOMETRY_VERTEX_COUNT, 96'd0});
        issue_and_check(12'h520,
            {32'd0, 29'd0, (PROBE_ENABLE != 0), (PROBE_ENABLE != 0), (PROBE_ENABLE != 0),
             31'd0, (PROBE_ENABLE != 0), GEOMETRY_TRIANGLE_COUNT});
        issue_and_check(12'h530, PROBE_ENABLE ?
            {96'd0, 32'h80ae0143} : 128'd0);
        issue_and_check(12'h540, PROBE_ENABLE ?
            {32'ha0000004, 32'ha0000003, 32'ha0000002, 32'ha0000001} : 128'd0);
        issue_and_check(12'h550, PROBE_ENABLE ?
            {32'ha0000008, 32'ha0000007, 32'ha0000006, 32'ha0000005} : 128'd0);
        issue_and_check(12'h560, PROBE_ENABLE ?
            {32'ha000000c, 32'ha000000b, 32'ha000000a, 32'ha0000009} : 128'd0);
        issue_and_check(12'h570, PROBE_ENABLE ?
            {96'd0, 32'ha000000d} : 128'd0);
        issue_and_check(12'h580, PROBE_ENABLE ?
            {32'ha0000011, 32'ha0000010, 32'ha000000f, 32'ha000000e} : 128'd0);
        issue_and_check(12'h590, PROBE_ENABLE ?
            {32'ha0000015, 32'ha0000014, 32'ha0000013, 32'ha0000012} : 128'd0);
        issue_and_check(12'h5a0, PROBE_ENABLE ?
            {32'ha0000019, 32'ha0000018, 32'ha0000017, 32'ha0000016} : 128'd0);
        issue_and_check(12'h5b0, PROBE_ENABLE ?
            {96'd0, 32'ha000001a} : 128'd0);
        issue_and_check(12'h500, 128'd0);
        issue_and_check(12'h5c0, PROBE_ENABLE ? 128'h1234 : 128'd0);
        issue_and_check(12'h5d0, PROBE_ENABLE ? 128'h5678 : 128'd0);
        issue_and_check(12'h600, 128'd0);
        issue_and_check(12'h200, {DATA_WIDTH{1'b0}});
        issue_and_check(12'h300, {DATA_WIDTH{1'b0}});

        $display("PASS minimal control path preserves operational ABI, fault syndrome and geometry trace counts");
        $finish;
    end

    initial begin
        #20000;
        fail("simulation timeout");
    end

endmodule

module tb_mygpu_control_read_mux_probe_disabled;
    tb_mygpu_control_read_mux_nodebug #(.PROBE_ENABLE(0)) test();
endmodule
