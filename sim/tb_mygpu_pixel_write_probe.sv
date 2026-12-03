`timescale 1ns / 1ps
module tb_mygpu_pixel_write_probe;
    reg clk=0, resetn=0, clear=0, tile_start=0, start_writer=0, enable=1;
    always #1.25 clk=~clk;
    reg [10:0] x=71;
    reg [9:0] y=15;
    reg [6:0] col=4;
    reg [5:0] row=0;
    reg [31:0] seq=0;
    reg [3:0] wr_en=0;
    reg [5:0] wr_addr=0;
    reg [31:0] wr_color=0, wr_depth=0, wr_triangle=0;
    reg extra_clear=0, inject_error=0;
    wire active;
    wire [1:0] bank;
    wire [5:0] bank_addr;
    wire store_valid;
    wire [127:0] store_data;
    wire [7:0] flush_index;
    wire [127:0] flush_data, writer_wdata;
    wire [3:0] flush_mask;
    wire flush_capture, writer_busy, writer_done, writer_error;
    wire [63:0] awaddr;
    wire [7:0] awlen;
    wire [15:0] wstrb;
    wire awvalid, wvalid, wlast, bready;
    reg awready=0, wready=0, bvalid=0;
    integer pending_b=0, cycles=0, mode=0;
    reg [15:0] rng=16'h1234;
    wire [127:0] observed_wdata = writer_wdata ^
        ((mode==3 && flush_index[7:2]=={y[3:0],x[3:2]}) ?
        (128'hff << (x[1:0]*32)) : 128'd0);
    wire [15:0] observed_wstrb = mode==4 ? 16'h7777 : wstrb;
    reg rop_valid=0;
    reg [31:0] rop_triangle=0, rop_color=0, rop_depth=0;
    reg [511:0] rop_details=0;
    wire [511:0] result_details;
    wire result_valid;
    wire [703:0] result_data;
    reg [703:0] saved;
    wire [31:0] status_word=result_data[31:0];
    wire [31:0] beat_word=result_data[351:320];
    wire [31:0] store_meta=result_data[447:416];
    integer snapshots=0;
    function [31:0] word(input integer n);
        word=result_data[n*32 +: 32];
    endfunction

    mygpu_tile_store_bram store (
        .clk(clk), .resetn(resetn), .clear_valid(tile_start || extra_clear),
        .clear_color(32'hff808080), .flush_mode(writer_busy || start_writer),
        .raster_read_addr0(6'd0), .raster_write_en0(wr_en[0]),
        .raster_write_depth_en0(1'b1), .raster_write_addr0(wr_addr),
        .raster_write_depth0(wr_depth), .raster_write_color0(wr_color),
        .raster_read_addr1(6'd0), .raster_write_en1(wr_en[1]),
        .raster_write_depth_en1(1'b1), .raster_write_addr1(wr_addr),
        .raster_write_depth1(wr_depth), .raster_write_color1(wr_color),
        .raster_read_addr2(6'd0), .raster_write_en2(wr_en[2]),
        .raster_write_depth_en2(1'b1), .raster_write_addr2(wr_addr),
        .raster_write_depth2(wr_depth), .raster_write_color2(wr_color),
        .raster_read_addr3(6'd0), .raster_write_en3(wr_en[3]),
        .raster_write_depth_en3(1'b1), .raster_write_addr3(wr_addr),
        .raster_write_depth3(wr_depth), .raster_write_color3(wr_color),
        .flush_read_index(flush_index), .flush_read_data(flush_data),
        .flush_read_valid_mask(flush_mask),
        .watch_enable(active), .watch_bank(bank), .watch_addr(bank_addr),
        .write_triangle(wr_triangle), .watch_valid(store_valid), .watch_data(store_data)
    );
    mygpu_framebuffer_writer writer (
        .clk(clk), .resetn(resetn), .start(start_writer),
        .target_base_addr(64'h000000018f000000), .framebuffer_stride_bytes(32'd2560),
        .tile_x_base({col,4'b0}), .tile_y_base({row,4'b0}),
        .tile_read_index(flush_index), .tile_read_data(flush_data),
        .tile_read_capture(flush_capture),
        .busy(writer_busy), .done(writer_done), .error(writer_error),
        .m_axi_awaddr(awaddr), .m_axi_awlen(awlen),
        .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(writer_wdata), .m_axi_wstrb(wstrb),
        .m_axi_wvalid(wvalid), .m_axi_wready(wready), .m_axi_wlast(wlast),
        .m_axi_bvalid(bvalid), .m_axi_bready(bready), .m_axi_bresp(2'd0)
    );
    mygpu_pixel_write_probe probe (
        .clk(clk), .resetn(resetn), .clear(clear),
        .tile_start(tile_start), .tile_done(writer_done), .tile_error(writer_error || inject_error),
        .enable(enable), .x(x), .y(y), .tile_col(col), .tile_row(row),
        .tile_index(32'd4), .sequence_id(seq),
        .active(active), .bank(bank), .bank_addr(bank_addr),
        .rop_valid(rop_valid), .rop_triangle(rop_triangle), .rop_color(rop_color),
        .rop_depth(rop_depth), .store_valid(store_valid), .store_data(store_data),
        .rop_details(rop_details), .result_details(result_details),
        .flush_capture(flush_capture), .flush_index(flush_index),
        .flush_data(flush_data), .flush_valid_mask(flush_mask),
        .awvalid(awvalid), .awready(awready), .awaddr(awaddr),
        .wvalid(wvalid), .wready(wready), .wdata(observed_wdata), .wstrb(observed_wstrb),
        .result_valid(result_valid), .result_data(result_data)
    );

    always @(negedge clk) if(resetn) begin
        rng={rng[14:0],rng[15]^rng[13]^rng[12]^rng[10]};
        awready=rng[0]; wready=rng[1];
    end
    always @(posedge clk) if(resetn) begin
        cycles++;
        if(cycles>60000) $fatal(1,"probe simulation timeout");
        case ({wvalid && wready && wlast, bvalid && bready})
            2'b10: pending_b <= pending_b+1;
            2'b01: pending_b <= pending_b-1;
        endcase
        if(bvalid && bready) bvalid<=0;
        else if(pending_b>0 && rng[2]) bvalid<=1;
        if(result_valid) snapshots++;
    end

    task draw_pixel(input integer triangle_tag, input [31:0] color, input bit commit);
        @(negedge clk);
        rop_valid=1; rop_triangle=triangle_tag; rop_color=color; rop_depth=1000-triangle_tag;
        rop_details={16{32'h10203000 + triangle_tag}};
        @(negedge clk);
        rop_valid=0; wr_en=commit ? (4'b1 << bank) : 0;
        rop_details={16{32'hdeadbeef}}; // A later rejected fragment cannot replace the winner.
        wr_addr=bank_addr ^ (mode==5 ? 6'd1 : 6'd0);
        wr_triangle=triangle_tag; wr_color=color; wr_depth=1000-triangle_tag;
        @(negedge clk); wr_en=0;
        repeat(4) @(negedge clk);
    endtask

    initial begin
        repeat(8) @(negedge clk); resetn=1;
        for(integer b=0;b<4;b++) begin
            for(integer m=0;m<6;m++) begin
                @(negedge clk); clear=1;
                @(negedge clk); clear=0;
                x=11'd70+(b%2); y=10'd14+(b/2); seq++; mode=m;
                tile_start=1;
                @(negedge clk); tile_start=0;
                repeat(4) @(negedge clk);
                draw_pixel(9,32'hff102030,m!=1);
                draw_pixel(65,32'hff120904,m!=1);
                if(m==2) begin
                    extra_clear=1; @(negedge clk); extra_clear=0;
                    repeat(4) @(negedge clk);
                end
                start_writer=1; @(negedge clk); start_writer=0;
                wait(result_valid); @(negedge clk);
                if(word(15)!==32'h50585031 || word(1)!==65 ||
                   word(3)!=={6'd0,y,5'd0,x} || word(16)!==4 || word(17)!==seq)
                    $fatal(1,"incoherent tag bank=%0d mode=%0d",b,m);
                if(!status_word[17] || status_word[7] || !status_word[1] ||
                   status_word[9:8]!==b[1:0] || !status_word[3] || !status_word[5])
                    $fatal(1,"stage status bank=%0d mode=%0d status=%h",b,m,word(0));
                if(word(4)!==32'hff120904 || word(11)!==935)
                    $fatal(1,"ROP record mismatch");
                if(result_details!=={16{32'h10203041}})
                    $fatal(1,"ROP inputs must snapshot only the accepted write");
                if(m==1 || m==5) begin
                    if(status_word[2] || status_word[4] || word(2)!==0 || word(5)!==0)
                        $fatal(1,"lost store was not detected");
                end else if(!status_word[2] || !status_word[6] || word(2)!==65 ||
                            word(5)!==32'hff120904 || word(12)!==935 ||
                            store_meta[7:6]!==b[1:0] || store_meta[5:0]!==bank_addr)
                    $fatal(1,"actual BRAM record mismatch");
                if(status_word[4] !== (m!=1 && m!=2 && m!=5))
                    $fatal(1,"lost validity was not detected");
                if(word(6)!==((m==1 || m==2 || m==5)?32'hff808080:32'hff120904))
                    $fatal(1,"flush color/valid mismatch");
                if(word(7)!==(word(6)^(m==3?32'hff:32'd0)))
                    $fatal(1,"AXI corruption was not detected");
                if(beat_word[3:0] !== (m==4?4'h7:4'hf) ||
                   beat_word[9:8]!==x[1:0] || beat_word[23:16]!=={6'd0,x[3:2]} ||
                   {word(9),word(8)}!==64'h18f000000+y*2560+col*64)
                    $fatal(1,"AXI address/beat/strobe mismatch");
                saved=result_data;
                repeat(8) @(negedge clk);
                col=5; tile_start=1; @(negedge clk); tile_start=0;
                repeat(8) @(negedge clk);
                if(active || result_data!==saved)
                    $fatal(1,"unwatched tile overwrote snapshot");
                col=4;
            end
        end
        @(negedge clk); enable=0; tile_start=1;
        @(negedge clk); tile_start=0;
        if(active) $fatal(1,"disabled watch armed");
        repeat(6) @(negedge clk);
        if(snapshots!=24) $fatal(1,"duplicate/missing snapshot %0d",snapshots);
        enable=1; tile_start=1;
        @(negedge clk); tile_start=0; inject_error=1;
        wait(result_valid); @(negedge clk); inject_error=0;
        if(!status_word[7] || status_word[17] || status_word[6:1] || active)
            $fatal(1,"error snapshot not marked incomplete or contains stale stages");
        repeat(5) @(negedge clk);
        tile_start=1; @(negedge clk); tile_start=0;
        draw_pixel(123,32'hffeeeeee,1);
        clear=1; @(negedge clk); clear=0;
        repeat(5) @(negedge clk);
        if(active || result_valid) $fatal(1,"clear did not invalidate probe");
        $display("PASS PXP1 actual BRAM/writer: four banks, tags, AW/W/B stalls, lost write/valid, wrong address, corrupt W, partial strobes, lane reuse, error/clear");
        $finish;
    end
endmodule
