`timescale 1ns / 1ps

module tb_mygpu_tile_store_bram;

    localparam signed [31:0] DEPTH_CLEAR = 32'sh7fff_ffff;
    localparam [31:0] MASK_TEST_COLOR = 32'hffa0_30b0;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg clear_valid = 1'b0;
    reg [31:0] clear_color = 32'hff10_2030;
    reg flush_mode = 1'b0;
    reg [7:0] flush_read_index = 8'd0;

    reg [5:0] read_addr0 = 6'd0;
    reg [5:0] read_addr1 = 6'd0;
    reg [5:0] read_addr2 = 6'd0;
    reg [5:0] read_addr3 = 6'd0;
    wire read_valid0;
    wire read_valid1;
    wire read_valid2;
    wire read_valid3;
    wire signed [31:0] read_depth0;
    wire signed [31:0] read_depth1;
    wire signed [31:0] read_depth2;
    wire signed [31:0] read_depth3;
    wire [31:0] read_color0;
    wire [31:0] read_color1;
    wire [31:0] read_color2;
    wire [31:0] read_color3;

    reg write_en0 = 1'b0;
    reg write_en1 = 1'b0;
    reg write_en2 = 1'b0;
    reg write_en3 = 1'b0;
    reg write_depth_en0 = 1'b0;
    reg write_depth_en1 = 1'b0;
    reg write_depth_en2 = 1'b0;
    reg write_depth_en3 = 1'b0;
    reg [5:0] write_addr0 = 6'd0;
    reg [5:0] write_addr1 = 6'd0;
    reg [5:0] write_addr2 = 6'd0;
    reg [5:0] write_addr3 = 6'd0;
    reg signed [31:0] write_depth0 = 32'sd0;
    reg signed [31:0] write_depth1 = 32'sd0;
    reg signed [31:0] write_depth2 = 32'sd0;
    reg signed [31:0] write_depth3 = 32'sd0;
    reg [31:0] write_color0 = 32'd0;
    reg [31:0] write_color1 = 32'd0;
    reg [31:0] write_color2 = 32'd0;
    reg [31:0] write_color3 = 32'd0;
    wire [127:0] flush_read_data;
    wire [3:0] flush_read_valid_mask;

    always #5 clk = ~clk;

    mygpu_tile_store_bram #(
        .DEPTH_CLEAR(DEPTH_CLEAR)
    ) dut (
        .clk(clk), .resetn(resetn), .clear_valid(clear_valid),
        .clear_color(clear_color), .flush_mode(flush_mode),
        .raster_read_addr0(read_addr0),
        .raster_read_valid0(read_valid0),
        .raster_read_depth0(read_depth0),
        .raster_read_color0(read_color0),
        .raster_write_en0(write_en0),
        .raster_write_depth_en0(write_depth_en0),
        .raster_write_addr0(write_addr0),
        .raster_write_depth0(write_depth0),
        .raster_write_color0(write_color0),
        .raster_read_addr1(read_addr1),
        .raster_read_valid1(read_valid1),
        .raster_read_depth1(read_depth1),
        .raster_read_color1(read_color1),
        .raster_write_en1(write_en1),
        .raster_write_depth_en1(write_depth_en1),
        .raster_write_addr1(write_addr1),
        .raster_write_depth1(write_depth1),
        .raster_write_color1(write_color1),
        .raster_read_addr2(read_addr2),
        .raster_read_valid2(read_valid2),
        .raster_read_depth2(read_depth2),
        .raster_read_color2(read_color2),
        .raster_write_en2(write_en2),
        .raster_write_depth_en2(write_depth_en2),
        .raster_write_addr2(write_addr2),
        .raster_write_depth2(write_depth2),
        .raster_write_color2(write_color2),
        .raster_read_addr3(read_addr3),
        .raster_read_valid3(read_valid3),
        .raster_read_depth3(read_depth3),
        .raster_read_color3(read_color3),
        .raster_write_en3(write_en3),
        .raster_write_depth_en3(write_depth_en3),
        .raster_write_addr3(write_addr3),
        .raster_write_depth3(write_depth3),
        .raster_write_color3(write_color3),
        .flush_read_index(flush_read_index),
        .flush_read_data(flush_read_data),
        .flush_read_valid_mask(flush_read_valid_mask)
    );

    task write_quad;
        input [5:0] addr;
        input [3:0] bank_mask;
        input [31:0] color0;
        input [31:0] color1;
        input [31:0] color2;
        input [31:0] color3;
        begin
            @(negedge clk);
            {write_en3, write_en2, write_en1, write_en0} = bank_mask;
            write_depth_en0 = 1'b1;
            write_depth_en1 = 1'b1;
            write_depth_en2 = 1'b1;
            write_depth_en3 = 1'b1;
            write_addr0 = addr;
            write_addr1 = addr;
            write_addr2 = addr;
            write_addr3 = addr;
            write_depth0 = 32'sh0001_0000 + addr;
            write_depth1 = 32'sh0002_0000 + addr;
            write_depth2 = 32'sh0003_0000 + addr;
            write_depth3 = 32'sh0004_0000 + addr;
            write_color0 = color0;
            write_color1 = color1;
            write_color2 = color2;
            write_color3 = color3;
            @(negedge clk);
            write_en0 = 1'b0;
            write_en1 = 1'b0;
            write_en2 = 1'b0;
            write_en3 = 1'b0;
            write_depth_en0 = 1'b0;
            write_depth_en1 = 1'b0;
            write_depth_en2 = 1'b0;
            write_depth_en3 = 1'b0;
        end
    endtask

    task fail;
        input [255:0] reason;
        begin
            $display("FAIL %0s", reason);
            $finish;
        end
    endtask

    task check_partial_flush;
        input [7:0] index;
        input [3:0] expected_mask;
        integer pixel;
        begin
            @(negedge clk);
            flush_read_index = index;
            repeat (2) @(posedge clk);
            #1;
            if (flush_read_valid_mask !== expected_mask)
                $fatal(1, "index %0d: expected mask %b, got %b",
                       index, expected_mask, flush_read_valid_mask);
            for (pixel = 0; pixel < 4; pixel = pixel + 1)
                if (flush_read_data[pixel*32 +: 32] !==
                    (expected_mask[pixel] ? MASK_TEST_COLOR : clear_color))
                    $fatal(1, "index %0d: wrong color at pixel %0d", index, pixel);
        end
    endtask

    integer column;
    reg [3:0] even_mask, odd_mask;
    initial begin
        repeat (3) @(posedge clk);
        @(negedge clk);
        resetn = 1'b1;

        write_quad(6'd0, 4'b1111, 32'hff00_1000, 32'hff00_1001,
                   32'hff00_1010, 32'hff00_1011);
        write_quad(6'd1, 4'b1111, 32'hff00_1002, 32'hff00_1003,
                   32'hff00_1012, 32'hff00_1013);

        @(negedge clk);
        read_addr0 = 6'd0;
        read_addr1 = 6'd0;
        read_addr2 = 6'd0;
        read_addr3 = 6'd0;
        @(posedge clk);
        #1;
        if (!read_valid0 || read_color0 !== 32'hff00_1000 ||
            read_depth0 !== 32'sh0001_0000)
            fail("banked synchronous raster read");

        @(negedge clk);
        write_en0 = 1'b1;
        write_depth_en0 = 1'b0;
        write_addr0 = 6'd2;
        write_color0 = 32'hffab_cdef;
        @(negedge clk);
        write_en0 = 1'b0;
        read_addr0 = 6'd2;
        @(posedge clk);
        #1;
        if (!read_valid0 || read_color0 !== 32'hffab_cdef ||
            read_depth0 !== DEPTH_CLEAR)
            fail("color-only ROP write keeps clear depth");

        @(negedge clk);
        write_en0 = 1'b1;
        write_depth_en0 = 1'b1;
        write_addr0 = 6'd2;
        write_depth0 = 32'sh0012_3456;
        write_color0 = 32'hff55_aa55;
        @(negedge clk);
        write_en0 = 1'b0;
        write_depth_en0 = 1'b0;
        @(posedge clk);
        #1;
        if (!read_valid0 || read_color0 !== 32'hff55_aa55 ||
            read_depth0 !== 32'sh0012_3456)
            fail("depth-enabled ROP write");

        @(negedge clk);
        flush_mode = 1'b1;
        flush_read_index = 8'd0;
        // Synchronous BRAM read followed by the registered four-bank mux.
        repeat (2) @(posedge clk);
        #1;
        if (flush_read_data !==
            128'hff001003_ff001002_ff001001_ff001000)
            fail("four-pixel even-row flush beat");

        @(negedge clk);
        flush_read_index = 8'd16;
        repeat (2) @(posedge clk);
        #1;
        if (flush_read_data !==
            128'hff001013_ff001012_ff001011_ff001010)
            fail("four-pixel odd-row flush beat");

        @(negedge clk);
        flush_mode = 1'b0;
        clear_valid = 1'b1;
        @(negedge clk);
        clear_valid = 1'b0;
        flush_mode = 1'b1;
        flush_read_index = 8'd0;
        repeat (2) @(posedge clk);
        #1;
        if (flush_read_data !== {4{clear_color}})
            fail("valid-bit clear hides stale BRAM pixels");

        // Use a fresh pair of rows for each column. Only that column is
        // valid on the even row; the other three are valid on the odd row.
        for (column = 0; column < 4; column = column + 1) begin
            @(negedge clk);
            flush_mode = 1'b0;
            even_mask = 4'b0001 << column;
            odd_mask = ~even_mask;
            write_quad(8*column, {odd_mask[1:0], even_mask[1:0]},
                       MASK_TEST_COLOR, MASK_TEST_COLOR, MASK_TEST_COLOR, MASK_TEST_COLOR);
            write_quad(8*column + 1, {odd_mask[3:2], even_mask[3:2]},
                       MASK_TEST_COLOR, MASK_TEST_COLOR, MASK_TEST_COLOR, MASK_TEST_COLOR);
            flush_mode = 1'b1;
            check_partial_flush(32*column, even_mask);
            check_partial_flush(32*column + 16, odd_mask);
        end

        $display("PASS banked BRAM tile color/Z store and four-pixel flush");
        $finish;
    end

endmodule

module tb_mygpu_tile_raster_lane_bram_prefetch;

    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    wire [5:0] read_addr0;
    wire [5:0] read_addr1;
    wire [5:0] read_addr2;
    wire [5:0] read_addr3;
    reg read_valid0 = 1'b0;
    reg read_valid1 = 1'b0;
    reg read_valid2 = 1'b0;
    reg read_valid3 = 1'b0;
    reg signed [31:0] read_depth0 = 32'sd0;
    reg signed [31:0] read_depth1 = 32'sd0;
    reg signed [31:0] read_depth2 = 32'sd0;
    reg signed [31:0] read_depth3 = 32'sd0;
    reg [31:0] read_color0 = 32'd0;
    reg [31:0] read_color1 = 32'd0;
    reg [31:0] read_color2 = 32'd0;
    reg [31:0] read_color3 = 32'd0;
    wire write_en0;
    wire write_depth_en0;
    wire [5:0] write_addr0;
    wire signed [31:0] write_depth0;
    wire [31:0] write_color0;
    wire write_en1;
    wire write_en2;
    wire write_en3;
    wire busy;
    wire done;
    wire error;
    reg seen_addr0 = 1'b0;
    reg seen_addr1 = 1'b0;
    integer cycles = 0;

    always #5 clk = ~clk;

    always @(posedge clk) begin
        if (!resetn) begin
            read_valid0 <= 1'b0;
            read_valid1 <= 1'b0;
            read_valid2 <= 1'b0;
            read_valid3 <= 1'b0;
        end else begin
            read_valid0 <= 1'b1;
            read_valid1 <= 1'b1;
            read_valid2 <= 1'b1;
            read_valid3 <= 1'b1;
            read_color0 <= 32'hff00_0000 | read_addr0;
            read_color1 <= 32'hff10_0000 | read_addr1;
            read_color2 <= 32'hff20_0000 | read_addr2;
            read_color3 <= 32'hff30_0000 | read_addr3;
            case (read_addr0)
                6'd0: read_depth0 <= 32'sd101;
                6'd1: read_depth0 <= 32'sd103;
                default: read_depth0 <= 32'sd0;
            endcase
            case (read_addr1)
                6'd0: read_depth1 <= 32'sd101;
                6'd1: read_depth1 <= 32'sd103;
                default: read_depth1 <= 32'sd0;
            endcase
            read_depth2 <= 32'sd0;
            read_depth3 <= 32'sd0;
        end
    end

    mygpu_tile_raster_lane #(
        .TILE_READ_LATENCY(1)
    ) dut (
        .clk(clk), .resetn(resetn), .start(start),
        .setup_color(32'hffcc_8844), .setup_texture_enable(1'b0),
        .setup_pipeline_state(23'h000013),
        .setup_clear_color(32'hff00_0000),
        .clip_min_x_abs(11'd0), .clip_max_x_abs(11'd3),
        .clip_min_y_abs(10'd0), .clip_max_y_abs(10'd0),
        .setup_a0(32'sd0), .setup_b0(32'sd0), .setup_c0(32'sd1),
        .setup_a1(32'sd0), .setup_b1(32'sd0), .setup_c1(32'sd1),
        .setup_a2(32'sd0), .setup_b2(32'sd0), .setup_c2(32'sd1),
        .setup_z_dx(32'sd1), .setup_z_dy(32'sd0),
        .setup_z_c(32'sd100),
        .setup_u_dx(32'sd0), .setup_u_dy(32'sd0), .setup_u_c(32'sd0),
        .setup_v_dx(32'sd0), .setup_v_dy(32'sd0), .setup_v_c(32'sd0),
        .setup_inv_w_dx(32'sd0), .setup_inv_w_dy(32'sd0),
        .setup_inv_w_c(32'sd65536),
        .setup_color_fractional(1'b0),
        .setup_color_a_dx(16'sd0), .setup_color_a_dy(16'sd0),
        .setup_color_a_c(32'sd255),
        .setup_color_r_dx(16'sd0), .setup_color_r_dy(16'sd0),
        .setup_color_r_c(32'sd204),
        .setup_color_g_dx(16'sd0), .setup_color_g_dy(16'sd0),
        .setup_color_g_c(32'sd136),
        .setup_color_b_dx(16'sd0), .setup_color_b_dy(16'sd0),
        .setup_color_b_c(32'sd68),
        .probe_enable(1'b0), .probe_x(11'd0), .probe_y(10'd0),
        .setup_triangle_index(32'd0),
        .setup_texture_index(12'd0),
        .texture_req_valid(), .texture_req_ready(1'b0),
        .texture_req_u0(), .texture_req_v0(),
        .texture_req_u1(), .texture_req_v1(),
        .texture_req_u2(), .texture_req_v2(),
        .texture_req_u3(), .texture_req_v3(),
        .texture_req_mask(),
        .texture_rsp_valid(1'b0), .texture_rsp_error(1'b0),
        .texture_rsp_texel0(32'd0), .texture_rsp_texel1(32'd0),
        .texture_rsp_texel2(32'd0), .texture_rsp_texel3(32'd0),
        .tile_read_addr0(read_addr0), .tile_read_valid0(read_valid0),
        .tile_read_depth0(read_depth0), .tile_read_color0(read_color0),
        .tile_read_addr1(read_addr1), .tile_read_valid1(read_valid1),
        .tile_read_depth1(read_depth1), .tile_read_color1(read_color1),
        .tile_read_addr2(read_addr2), .tile_read_valid2(read_valid2),
        .tile_read_depth2(read_depth2), .tile_read_color2(read_color2),
        .tile_read_addr3(read_addr3), .tile_read_valid3(read_valid3),
        .tile_read_depth3(read_depth3), .tile_read_color3(read_color3),
        .tile_write_en0(write_en0),
        .tile_write_depth_en0(write_depth_en0),
        .tile_write_addr0(write_addr0),
        .tile_write_depth0(write_depth0),
        .tile_write_color0(write_color0),
        .tile_write_en1(write_en1), .tile_write_depth_en1(),
        .tile_write_addr1(), .tile_write_depth1(), .tile_write_color1(),
        .tile_write_en2(write_en2), .tile_write_depth_en2(),
        .tile_write_addr2(), .tile_write_depth2(), .tile_write_color2(),
        .tile_write_en3(write_en3), .tile_write_depth_en3(),
        .tile_write_addr3(), .tile_write_depth3(), .tile_write_color3(),
        .busy(busy), .done(done), .error(error)
    );

    always @(posedge clk) begin
        if (resetn) begin
            cycles = cycles + 1;
            if (write_en1 || write_en2 || write_en3) begin
                $display("FAIL synchronous tile read accepted a rejected pixel");
                $finish;
            end
            if (write_en0) begin
                if (!write_depth_en0 ||
                    write_color0 !== 32'hffcc_8844) begin
                    $display("FAIL malformed BRAM-backed raster write");
                    $finish;
                end
                case (write_addr0)
                    6'd0: begin
                        if (write_depth0 !== 32'sd100 || seen_addr0) begin
                            $display("FAIL first prefetched quad depth=%0d",
                                     write_depth0);
                            $finish;
                        end
                        seen_addr0 = 1'b1;
                    end
                    6'd1: begin
                        if (write_depth0 !== 32'sd102 || seen_addr1) begin
                            $display("FAIL second prefetched quad depth=%0d",
                                     write_depth0);
                            $finish;
                        end
                        seen_addr1 = 1'b1;
                    end
                    default: begin
                        $display("FAIL unexpected prefetched write addr=%0d",
                                 write_addr0);
                        $finish;
                    end
                endcase
            end
            if (cycles > 100) begin
                $display("FAIL synchronous BRAM raster prefetch timeout");
                $finish;
            end
        end
    end

    initial begin
        repeat (3) @(posedge clk);
        @(negedge clk);
        resetn = 1'b1;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        wait (done);
        @(posedge clk);
        #1;
        if (error || !seen_addr0 || !seen_addr1) begin
            $display("FAIL BRAM prefetch completion seen=%b%b error=%b",
                     seen_addr1, seen_addr0, error);
            $finish;
        end
        $display("PASS raster lane synchronous BRAM next-quad prefetch");
        $finish;
    end

endmodule

module tb_mygpu_tile_raster_lane_textured_probe_prefetch #(
    parameter integer PASSIVE = 0,
    parameter integer BANK = 0,
    parameter integer FRACTION = 0,
    parameter integer TEXTURED = 1,
    parameter integer REJECT = 0,
    parameter integer BOOST_SEQUENCE = 0
);

    localparam integer NATIVE_U = BOOST_SEQUENCE ? 4096 : 8192;
    localparam integer NATIVE_V = BOOST_SEQUENCE ? 2048 : 4096;
    localparam integer NATIVE_W = BOOST_SEQUENCE ? 16384 : 32768;
    reg precision_boost = 0;
    integer sign_factor = 1;
    integer launch;
    wire signed [31:0] plane_u_c =
        (sign_factor * NATIVE_U) << (FRACTION + (precision_boost ? 8 : 0));
    wire signed [31:0] plane_v_c =
        (sign_factor * NATIVE_V) << (FRACTION + (precision_boost ? 8 : 0));
    wire signed [31:0] plane_w_c =
        NATIVE_W << (FRACTION + (precision_boost ? 8 : 0));
    reg clk = 1'b0;
    reg resetn = 1'b0;
    reg start = 1'b0;
    wire [5:0] read_addr0;
    wire [5:0] read_addr1;
    wire [5:0] read_addr2;
    wire [5:0] read_addr3;
    reg read_valid0 = 1'b0;
    reg read_valid1 = 1'b0;
    reg read_valid2 = 1'b0;
    reg read_valid3 = 1'b0;
    reg signed [31:0] read_depth0 = 32'sd0;
    reg signed [31:0] read_depth1 = 32'sd0;
    reg signed [31:0] read_depth2 = 32'sd0;
    reg signed [31:0] read_depth3 = 32'sd0;
    reg [31:0] read_color0 = 32'd0;
    reg [31:0] read_color1 = 32'd0;
    reg [31:0] read_color2 = 32'd0;
    reg [31:0] read_color3 = 32'd0;
    wire texture_req_valid;
    reg texture_req_ready = 1'b0;
    reg texture_rsp_valid = 1'b0;
    wire write_en0;
    wire [5:0] write_addr0;
    wire [31:0] write_color0;
    wire [31:0] watch_color;
    wire write_en1;
    wire write_en2;
    wire write_en3;
    wire probe_result_valid;
    wire [31:0] probe_result_status;
    wire probe_result_output_enabled;
    wire probe_result_textured;
    wire [1:0] probe_result_pixel;
    wire [31:0] probe_result_triangle;
    wire signed [31:0] probe_result_u_over_w;
    wire signed [31:0] probe_result_v_over_w;
    wire signed [31:0] probe_result_inv_w;
    wire signed [31:0] probe_result_u;
    wire signed [31:0] probe_result_v;
    wire [31:0] probe_result_texel;
    wire [31:0] probe_result_primary;
    wire [31:0] probe_result_destination;
    wire [31:0] probe_result_final;
    wire signed [31:0] probe_result_depth;
    wire [31:0] probe_result_pipeline_state;
    wire [31:0] probe_result_texture_index;
    wire signed [31:0] probe_result_u_dx;
    wire signed [31:0] probe_result_u_dy;
    wire signed [31:0] probe_result_u_c;
    wire signed [31:0] probe_result_v_dx;
    wire signed [31:0] probe_result_v_dy;
    wire signed [31:0] probe_result_v_c;
    wire done;
    wire error;
    integer response_delay = -1;
    integer request_ready_delay = -1;
    integer cycles = 0;
    reg request_seen = 1'b0;
    reg write_seen = 1'b0;
    reg probe_seen = 1'b0;
    reg [31:0] probe_status_seen = 32'd0;
    wire watch_valid;
    wire [511:0] watch_details;
    function [31:0] detail_word;
        input integer n;
        detail_word = watch_details[n*32 +: 32];
    endfunction

    always #5 clk = ~clk;

    always @(posedge clk) begin
        if (!resetn) begin
            read_valid0 <= 1'b0;
            read_valid1 <= 1'b0;
            read_valid2 <= 1'b0;
            read_valid3 <= 1'b0;
        end else begin
            read_valid0 <= 1'b1;
            read_valid1 <= 1'b1;
            read_valid2 <= 1'b1;
            read_valid3 <= 1'b1;
            read_color0 <= BANK == 0 && read_addr0 == 6'd0 ?
                32'hff11_2233 : 32'hffde_ad00;
            read_color1 <= BANK == 1 && read_addr1 == 0 ? 32'hff11_2233 : 32'hffde_ad01;
            read_color2 <= BANK == 2 && read_addr2 == 0 ? 32'hff11_2233 : 32'hffde_ad02;
            read_color3 <= BANK == 3 && read_addr3 == 0 ? 32'hff11_2233 : 32'hffde_ad03;
            read_depth0 <= BANK == 0 && read_addr0 == 0 ? 32'sd101 : 32'sd50;
            read_depth1 <= BANK == 1 && read_addr1 == 0 ? 32'sd102 : 32'sd50;
            read_depth2 <= BANK == 2 && read_addr2 == 0 ? 32'sd101 : 32'sd50;
            read_depth3 <= BANK == 3 && read_addr3 == 0 ? 32'sd102 : 32'sd50;
        end
    end

    mygpu_tile_raster_lane #(
        .TILE_READ_LATENCY(1), .ENABLE_WRITE_DETAILS(PASSIVE),
        .VARYING_FRACTION_BITS(FRACTION), .EXTRA_PRECISION(BOOST_SEQUENCE)
    ) dut (
        .clk(clk), .resetn(resetn), .start(start),
        .write_watch_enable(PASSIVE != 0), .write_watch_bank(BANK[1:0]), .write_watch_addr(6'd0),
        .write_watch_valid(watch_valid), .write_watch_details(watch_details),
        .write_watch_color(watch_color),
        .texture_rsp_debug(32'hb0123401),
        .setup_color(32'hff14_1e28), .setup_texture_enable(TEXTURED != 0),
        .setup_pipeline_state(REJECT ? 23'h400217 : 23'h000013),
        .setup_clear_color(32'hff00_0000),
        .clip_min_x_abs(11'd0), .clip_max_x_abs(11'd3),
        .clip_min_y_abs(10'd0), .clip_max_y_abs(PASSIVE ? 10'd1 : 10'd0),
        .setup_a0(32'sd0), .setup_b0(32'sd0), .setup_c0(32'sd1),
        .setup_a1(32'sd0), .setup_b1(32'sd0), .setup_c1(32'sd1),
        .setup_a2(32'sd0), .setup_b2(32'sd0), .setup_c2(32'sd1),
        .setup_z_dx(32'sd1), .setup_z_dy(32'sd0),
        .setup_z_c(32'sd100),
        .setup_precision_boost(precision_boost),
        .setup_u_dx(32'sd0), .setup_u_dy(32'sd0),
        .setup_u_c(plane_u_c),
        .setup_v_dx(32'sd0), .setup_v_dy(32'sd0),
        .setup_v_c(plane_v_c),
        .setup_inv_w_dx(32'sd0), .setup_inv_w_dy(32'sd0),
        .setup_inv_w_c(plane_w_c),
        .setup_color_fractional(1'b0),
        .setup_color_a_dx(16'sd0), .setup_color_a_dy(16'sd0),
        .setup_color_a_c(32'sd255),
        .setup_color_r_dx(16'sd0), .setup_color_r_dy(16'sd0),
        .setup_color_r_c(32'sd20),
        .setup_color_g_dx(16'sd0), .setup_color_g_dy(16'sd0),
        .setup_color_g_c(32'sd30),
        .setup_color_b_dx(16'sd0), .setup_color_b_dy(16'sd0),
        .setup_color_b_c(32'sd40),
        .probe_enable(PASSIVE == 0), .probe_x({10'd0,BANK[0]}), .probe_y({9'd0,BANK[1]}),
        .setup_triangle_index(32'd23),
        .setup_texture_index(12'd37),
        .texture_req_valid(texture_req_valid),
        .texture_req_ready(texture_req_ready),
        .texture_req_u0(), .texture_req_v0(),
        .texture_req_u1(), .texture_req_v1(),
        .texture_req_u2(), .texture_req_v2(),
        .texture_req_u3(), .texture_req_v3(),
        .texture_req_mask(),
        .texture_rsp_valid(texture_rsp_valid), .texture_rsp_error(1'b0),
        .texture_rsp_texel0(REJECT ? 32'h0033_6699 : 32'hff33_6699),
        .texture_rsp_texel1(32'hff44_77aa),
        .texture_rsp_texel2(32'hff55_88bb),
        .texture_rsp_texel3(32'hff66_99cc),
        .tile_read_addr0(read_addr0), .tile_read_valid0(read_valid0),
        .tile_read_depth0(read_depth0), .tile_read_color0(read_color0),
        .tile_read_addr1(read_addr1), .tile_read_valid1(read_valid1),
        .tile_read_depth1(read_depth1), .tile_read_color1(read_color1),
        .tile_read_addr2(read_addr2), .tile_read_valid2(read_valid2),
        .tile_read_depth2(read_depth2), .tile_read_color2(read_color2),
        .tile_read_addr3(read_addr3), .tile_read_valid3(read_valid3),
        .tile_read_depth3(read_depth3), .tile_read_color3(read_color3),
        .tile_write_en0(write_en0), .tile_write_depth_en0(),
        .tile_write_addr0(write_addr0), .tile_write_depth0(),
        .tile_write_color0(write_color0),
        .tile_write_en1(write_en1), .tile_write_depth_en1(),
        .tile_write_addr1(), .tile_write_depth1(), .tile_write_color1(),
        .tile_write_en2(write_en2), .tile_write_depth_en2(),
        .tile_write_addr2(), .tile_write_depth2(), .tile_write_color2(),
        .tile_write_en3(write_en3), .tile_write_depth_en3(),
        .tile_write_addr3(), .tile_write_depth3(), .tile_write_color3(),
        .probe_result_valid(probe_result_valid),
        .probe_result_status(probe_result_status),
        .probe_result_output_enabled(probe_result_output_enabled),
        .probe_result_textured(probe_result_textured),
        .probe_result_pixel(probe_result_pixel),
        .probe_result_triangle(probe_result_triangle),
        .probe_result_u_over_w(probe_result_u_over_w),
        .probe_result_v_over_w(probe_result_v_over_w),
        .probe_result_inv_w(probe_result_inv_w),
        .probe_result_u(probe_result_u),
        .probe_result_v(probe_result_v),
        .probe_result_texel(probe_result_texel),
        .probe_result_primary(probe_result_primary),
        .probe_result_destination(probe_result_destination),
        .probe_result_final(probe_result_final),
        .probe_result_depth(probe_result_depth),
        .probe_result_pipeline_state(probe_result_pipeline_state),
        .probe_result_texture_index(probe_result_texture_index),
        .probe_result_u_dx(probe_result_u_dx),
        .probe_result_u_dy(probe_result_u_dy),
        .probe_result_u_c(probe_result_u_c),
        .probe_result_v_dx(probe_result_v_dx),
        .probe_result_v_dy(probe_result_v_dy),
        .probe_result_v_c(probe_result_v_c),
        .busy(), .done(done), .error(error)
    );

    always @(posedge clk) begin
        texture_rsp_valid <= 1'b0;
        if (resetn) begin
            cycles = cycles + 1;
            if (texture_req_valid && !request_seen &&
                request_ready_delay < 0) begin
                request_ready_delay = 3;
            end
            if (request_ready_delay > 0)
                request_ready_delay = request_ready_delay - 1;
            else if (request_ready_delay == 0) begin
                texture_req_ready <= 1'b1;
                request_ready_delay = -2;
            end
            if (texture_req_valid && texture_req_ready && !request_seen) begin
                request_seen <= 1'b1;
                texture_req_ready <= 1'b0;
                response_delay = 4;
            end
            if (response_delay > 0)
                response_delay = response_delay - 1;
            else if (response_delay == 0) begin
                texture_rsp_valid <= 1'b1;
                response_delay = -1;
            end
            if (write_en0) begin
                if (write_addr0 !== 6'd0 ||
                    write_color0 !== (TEXTURED ? 32'hff33_6699 : 32'hff14_1e28) || REJECT) begin
                    $display("FAIL textured probe write addr=%0d color=%h",
                             write_addr0, write_color0);
                    $finish;
                end
                write_seen <= 1'b1;
            end
            if (PASSIVE && |{write_en3,write_en2,write_en1,write_en0}) begin
                if ({write_en3,write_en2,write_en1,write_en0} !== (4'b1 << BANK)) begin
                    $display("FAIL passive lane wrote rejected bank");
                    $finish;
                end
                write_seen <= 1;
            end
            if (!PASSIVE && (write_en1 || write_en2 || write_en3)) begin
                $display("FAIL textured probe wrote rejected pixel");
                $finish;
            end
            if (PASSIVE && dut.state == dut.ST_PROBE_CONVERT) begin
                $display("FAIL passive inputs entered legacy probe state");
                $finish;
            end
            if (PASSIVE && watch_valid) begin
                if (detail_word(0) !== 32'h50494e31 || detail_word(1) !== (TEXTURED ? 3 : 1) ||
                    detail_word(2) !== 23 || detail_word(3) !== 32'h13 ||
                    detail_word(4) !== sign_factor*NATIVE_U || detail_word(5) !== sign_factor*NATIVE_V ||
                    detail_word(6) !== NATIVE_W || detail_word(7) !== (TEXTURED ? sign_factor*16384 : 0) ||
                    detail_word(8) !== (TEXTURED ? sign_factor*8192 : 0) ||
                    detail_word(9) !== (TEXTURED ? (32'hff336699 + BANK*32'h00111111) : 32'd0) ||
                    detail_word(10) !== 32'hff141e28 || detail_word(11) !== 32'hff112233 ||
                    detail_word(12) !== (TEXTURED ? 32'hb0123401 : 32'd0) ||
                    detail_word(13) !== (TEXTURED ? 32'd37 : 32'hffffffff) ||
                    detail_word(14) !== (100 + BANK%2) ||
                    detail_word(15) !== ((BANK/2)*65536 + BANK%2) ||
                    watch_color !== (TEXTURED ? detail_word(9) : detail_word(10)) || REJECT) begin
                    $display("FAIL passive ROP input association %h", watch_details);
                    $finish;
                end
                probe_seen <= 1;
            end
            if (!PASSIVE && probe_result_valid) begin
                probe_status_seen = probe_status_seen |
                    probe_result_status;
                if (probe_result_status[0] &&
                    (!probe_result_output_enabled ||
                    !probe_result_textured ||
                    probe_result_pixel !== 2'd0 ||
                    probe_result_triangle !== 32'd23 ||
                    probe_result_u_over_w !== sign_factor*NATIVE_U ||
                    probe_result_v_over_w !== sign_factor*NATIVE_V ||
                    probe_result_inv_w !== NATIVE_W ||
                    probe_result_u !== sign_factor*16384 ||
                    probe_result_v !== sign_factor*8192 ||
                    probe_result_texel !== 32'hff33_6699 ||
                    probe_result_primary !== 32'hff14_1e28 ||
                    probe_result_destination !== 32'hff11_2233 ||
                    probe_result_final !== 32'hff33_6699 ||
                    probe_result_depth !== 32'sd100 ||
                    probe_result_pipeline_state !== (32'h0000_0013 | (precision_boost ? 32'h80000000 : 0)) ||
                    probe_result_texture_index !== 32'd37 ||
                    probe_result_u_dx !== 32'sd0 ||
                    probe_result_u_dy !== 32'sd0 ||
                    probe_result_u_c !== plane_u_c ||
                    probe_result_v_dx !== 32'sd0 ||
                    probe_result_v_dy !== 32'sd0 ||
                    probe_result_v_c !== plane_v_c)) begin
                    $display("FAIL textured probe metadata pixel=%0d triangle=%0d uow=%0d vow=%0d invw=%0d u=%0d v=%0d texel=%h primary=%h dst=%h final=%h depth=%0d",
                             probe_result_pixel, probe_result_triangle,
                             probe_result_u_over_w,
                             probe_result_v_over_w,
                             probe_result_inv_w, probe_result_u,
                             probe_result_v, probe_result_texel,
                             probe_result_primary,
                             probe_result_destination,
                             probe_result_final, probe_result_depth);
                    $finish;
                end
                if (probe_result_status[0])
                    probe_seen <= 1'b1;
            end
            if (cycles > 500) begin
                $display("FAIL textured prefetch probe timeout");
                $finish;
            end
        end
    end

    initial begin
        repeat (3) @(posedge clk);
        @(negedge clk);
        resetn = 1'b1;
        for (launch=0; launch<(BOOST_SEQUENCE ? 4 : 1); launch=launch+1) begin
            @(negedge clk);
            precision_boost = BOOST_SEQUENCE && !launch[0];
            sign_factor = BOOST_SEQUENCE && (launch == 1 || launch == 2) ? -1 : 1;
            cycles=0; request_seen=0; write_seen=0; probe_seen=0;
            probe_status_seen=0; request_ready_delay=-1; response_delay=-1;
            texture_req_ready=0; texture_rsp_valid=0;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        wait (done);
        @(posedge clk);
        #1;
        if (error || request_seen != (TEXTURED != 0) ||
            write_seen != (REJECT == 0) || probe_seen != (REJECT == 0)) begin
            $display("FAIL textured prefetch probe completion request=%b write=%b probe=%b error=%b",
                     request_seen, write_seen, probe_seen, error);
            $finish;
        end
        if (!PASSIVE && (probe_status_seen & 32'h07fe_0007) !== 32'h07fe_0007) begin
            $display("FAIL staged fragment probe status=%h",
                     probe_status_seen);
            $finish;
        end
            @(negedge clk);
            $display("PROBE_PRECISION launch=%0d boost=%0d sign=%0d", launch, precision_boost, sign_factor);
        end
        $display("PASS textured fragment probe survives next-quad prefetch");
        $finish;
    end

endmodule
