// Simulation-only captured resources and passive event tracing. No forced RTL
// signals. The Python checker uses original row-major pixels, not DUT memory.
reg [255:0] pair_records [0:7];
reg [127:0] pair_descriptors [0:11];
reg [127:0] pair_memory [0:65535];
wire [11:0] pair_slot = pair_records[4*draw_number][79:68];
wire [127:0] pair_descriptor = pair_descriptors[pair_slot];
initial if (QUAKE_PAIR_TEST) begin
    $readmemh("pair_geometry.mem",pair_records);
    $readmemh("pair_descriptors.mem",pair_descriptors);
    $readmemh("pair_textures.mem",pair_memory);
end
function automatic [127:0] pair_memory_line(input reg [63:0] addr);
    reg [127:0] data;
    begin
        if (addr<64'h98000000 || addr>=64'h98100000 || addr[3:0]!=0)
            $fatal(1,"pair memory out of bounds %h",addr);
        data=pair_memory[(addr-64'h98000000)/16];
        if ($isunknown(data)) $fatal(1,"pair memory uninitialized %h",addr);
        pair_memory_line=data;
    end
endfunction
function automatic bit pair_covered(input integer x,y);
    longint signed px,py,x0,x1,x2,y0,y1,y2,e0,e1,e2;
    begin
        px=x*16+8; py=y*16+8;
        x0=$signed(qvertex0[15:0]); y0=$signed(qvertex0[31:16]);
        x1=$signed(qvertex1[15:0]); y1=$signed(qvertex1[31:16]);
        x2=$signed(qvertex2[15:0]); y2=$signed(qvertex2[31:16]);
        e0=(x1-x0)*(py-y0)-(y1-y0)*(px-x0);
        e1=(x2-x1)*(py-y1)-(y2-y1)*(px-x1);
        e2=(x0-x2)*(py-y2)-(y0-y2)*(px-x2);
        // This captured tile has no pixel centres exactly on an edge.
        pair_covered=e0>0 && e1>0 && e2>0;
    end
endfunction
wire [127:0] pair_dest={raster.fragment_input_destination3,raster.fragment_input_destination2,
    raster.fragment_input_destination1,raster.fragment_input_destination0};
wire [127:0] pair_primary={raster.fragment_input_primary3,raster.fragment_input_primary2,
    raster.fragment_input_primary1,raster.fragment_input_primary0};
wire [23:0] pair_addr={raster.fragment_input_addr3,raster.fragment_input_addr2,
    raster.fragment_input_addr1,raster.fragment_input_addr0};
wire [3:0] pair_enable={raster.fragment_input_enable3,raster.fragment_input_enable2,
    raster.fragment_input_enable1,raster.fragment_input_enable0};
reg [5:0] pair_read_return_addr;
always @(posedge clk) pair_read_return_addr <= rd_addr[0];
always @(posedge clk) if (resetn && pair_case) begin
    if (raster.capture_pending0 && pair_read_return_addr !== raster.quad_bank_addr)
        $fatal(1,"pair stale tile read run=%0d draw=%0d quad=%0d returned=%0d incoming_z=%h stored_z=%h",
            tile_number,draw_number,raster.quad_bank_addr,pair_read_return_addr,
            raster.cur_depth,rd_depth[0]);
    if (tex_valid && selected_ready)
        $display("PAIR_REQUEST %0d %0d %0d %h %0d %0d %0d %0d %0d %0d %0d %0d",
            tile_number,draw_number,raster.texture_issue_meta[10:5],tex_mask,
            $signed(tex_u[0]),$signed(tex_v[0]),$signed(tex_u[1]),$signed(tex_v[1]),
            $signed(tex_u[2]),$signed(tex_v[2]),$signed(tex_u[3]),$signed(tex_v[3]));
    if (actual_valid)
        $display("PAIR_RESPONSE %0d %0d %h %h %h %h",tile_number,draw_number,
            actual_texel[0],actual_texel[1],actual_texel[2],actual_texel[3]);
    if (raster.fragment_input_valid)
        for(integer k=0;k<4;k++) if(pair_enable[k])
            $display("PAIR_FRAGMENT %0d %0d %0d %0d %h %h %h",tile_number,draw_number,k,
                pair_addr[6*k +: 6],pair_primary[32*k +: 32],pair_dest[32*k +: 32],selected_texel[k]);
    for(integer k=0;k<4;k++) if(wr_en[k])
        $display("PAIR_WRITE %0d %0d %0d %0d %h %h",tile_number,draw_number,k,
            wr_addr[k],wr_color[k],wr_depth[k]);
end
