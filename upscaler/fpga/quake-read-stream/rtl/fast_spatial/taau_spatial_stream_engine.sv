// Spatial, zero-jitter exact2x pipeline. Row ownership, not RAM reset, protects
// stored data. rst must invalidate the downstream DDR transaction epoch too.
// One descriptor is outstanding; compute overlaps draining the other row bank.
module taau_spatial_stream_engine #(
    parameter [32:0] MEMORY_BYTES=33'd1073741824,
    parameter integer TIMEOUT_CYCLES=1000000,
    parameter integer MAX_INPUT_WIDTH=2048
)(
    input wire clk,rst,memory_fault,
    input wire cmd_valid,output wire cmd_ready,input wire [63:0] cmd_id,
    input wire [13:0] cmd_input_width,cmd_input_height,cmd_output_width,cmd_output_height,
    input wire [31:0] cmd_color_base,cmd_color_stride,cmd_history_base,cmd_history_stride,
    input wire [31:0] cmd_output_base,cmd_output_stride,
    output reg done_valid,input wire done_ready,output reg [63:0] done_id,
    output reg [3:0] done_error,output reg [31:0] done_pixels,
    output reg fault,output wire busy,
    output wire desc_valid,input wire desc_ready,output wire desc_write,
    output wire [31:0] desc_addr,desc_bytes,output wire [15:0] desc_tag,
    output wire s_valid,input wire s_ready,output wire [255:0] s_data,
    output wire [31:0] s_keep,output wire s_last,
    input wire m_valid,output wire m_ready,input wire [255:0] m_data,
    input wire [31:0] m_keep,input wire m_last,
    input wire status_valid,output wire status_ready,input wire [3:0] status_code,
    input wire [15:0] status_tag,input wire [31:0] status_bytes
);
    localparam [3:0] IDLE=0,META=1,GEOMETRY=2,PLANE_MULTIPLY=3,PLANE_END=4,
        PLANE_CHECK=5,OVERLAP=6,RUN=7,COMPLETE=8;
    localparam [2:0] MEM_IDLE=0,MEM_MULTIPLY=1,MEM_ADDRESS=2,MEM_DESCRIPTOR=3,MEM_ACTIVE=4;
    localparam [1:0] INPUT_ROW=0,HISTORY_ROW=1,OUTPUT_ROW=2;
    localparam [3:0] OK=0,BAD_METADATA=1,BAD_LAYOUT=2,MEMORY_ERROR=3,MEMORY_TIMEOUT=4,MEMORY_PROTOCOL=5;
    reg [3:0] state;
    reg [2:0] mem_state;
    reg [13:0] iw,ih,ow,oh;
    reg [31:0] color_base,color_stride,history_base,history_stride,output_base,output_stride;
    reg [27:0] output_pixels;
    reg [1:0] plane;
    reg [63:0] plane_length,plane_end;
    (* syn_ramstyle="registers" *) reg [63:0] ends[0:2];
    reg [31:0] watchdog;
    wire [31:0] plane_base=plane==0?color_base:plane==1?history_base:output_base;
    wire [31:0] plane_stride=plane==0?color_stride:plane==1?history_stride:output_stride;
    wire [13:0] plane_height=plane==0?ih:oh;
    wire [31:0] plane_active_bytes=plane==0?{16'd0,iw,2'd0}:
        plane==1?{15'd0,ow,3'd0}:{16'd0,ow,2'd0};
    wire [31:0] plane_padded_bytes=(plane_active_bytes+31)&32'hffffffe0;

    reg [1:0] line_valid,row_ready,row_history_done;
    reg [13:0] line_number[0:1],row_number[0:1];
    reg [13:0] next_y,issue_x;
    reg compute_pending,issuing,compute_bank;
    wire [13:0] desired_y0=next_y==0?14'd0:next_y==oh-1?ih-1:(next_y-1)>>1;
    wire [13:0] desired_y1=desired_y0==ih-1?desired_y0:desired_y0+1'b1;
    wire top_present=line_valid[desired_y0[0]]&&line_number[desired_y0[0]]==desired_y0;
    wire bottom_present=line_valid[desired_y1[0]]&&line_number[desired_y1[0]]==desired_y1;
    wire row_slot_free=!row_ready[next_y[0]];
    wire [15:0] fraction_y=next_y==0||next_y==oh-1?16'd0:next_y[0]?16'h4000:16'hc000;
    reg [15:0] compute_fy;
    reg compute_top,compute_bottom;
    wire pixel_issue=state==RUN&&issuing&&!fault&&!memory_fault;
    wire [13:0] source_x0=issue_x==0?14'd0:issue_x==ow-1?iw-1:(issue_x-1)>>1;
    wire [13:0] source_x1=source_x0==iw-1?source_x0:source_x0+1'b1;
    wire [15:0] fraction_x=issue_x==0||issue_x==ow-1?16'd0:issue_x[0]?16'h4000:16'hc000;

    reg [1:0] mem_kind;
    reg mem_bank;
    reg [13:0] mem_row;
    reg [31:0] mem_base,mem_stride,job_address,job_bytes;
    reg [63:0] row_offset;
    reg [15:0] next_tag,job_tag;
    reg [10:0] beat_count,fetch_count;
    reg stream_finished;
    wire [31:0] remaining=job_bytes-({21'd0,beat_count}<<5);
    wire [31:0] expected_keep=remaining>=32?32'hffffffff:32'hffffffff>>(32-remaining[5:0]);
    wire expected_last=remaining<=32;
    wire descriptor_fire=desc_valid&&desc_ready;
    wire read_claim=(mem_state==MEM_ACTIVE||(mem_state==MEM_DESCRIPTOR&&descriptor_fire))&&mem_kind==INPUT_ROW;
    wire status_claim=mem_state==MEM_ACTIVE||(mem_state==MEM_DESCRIPTOR&&descriptor_fire);
    wire read_framing=m_keep==expected_keep&&m_last==expected_last;
    wire read_fire=m_valid&&m_ready;
    wire write_fire=s_valid&&s_ready;
    wire last_fire=(read_fire&&read_framing&&expected_last)||(write_fire&&s_last);
    wire status_fire=status_valid&&status_ready;
    wire stray_read=m_valid&&(!read_claim||(mem_state==MEM_ACTIVE&&stream_finished));
    wire stray_status=status_valid&&!status_claim;
    assign desc_valid=!rst&&!fault&&!memory_fault&&state==RUN&&mem_state==MEM_DESCRIPTOR;
    assign desc_write=mem_kind!=INPUT_ROW;
    assign desc_addr=job_address;assign desc_bytes=job_bytes;assign desc_tag=job_tag;
    assign m_ready=!rst&&!fault&&!memory_fault&&state==RUN&&mem_state==MEM_ACTIVE&&mem_kind==INPUT_ROW&&!stream_finished;
    assign status_ready=!rst&&!fault&&!memory_fault&&state==RUN&&mem_state==MEM_ACTIVE;
    assign busy=state!=IDLE||fault;
    assign cmd_ready=!rst&&!fault&&!memory_fault&&state==IDLE&&!m_valid&&!status_valid;

    // Input stores eight RGB24 pixels in six32-bit lanes per group. A pair
    // spanning groups7/8 uses old lane5 and new lane0, never two addresses
    // on the same physical read port. Pixel alpha is intentionally unused.
    wire [191:0] line_data0,line_data1;
    reg [191:0] line_write_data;
    reg [53:0] line_read_addresses;
    integer n;
    always @*begin
        for(integer p=0;p<8;p=p+1)line_write_data[p*24+:24]=m_data[p*32+:24];
        for(integer lane=0;lane<6;lane=lane+1)
            line_read_addresses[lane*9+:9]=(lane==0&&source_x1[2:0]==0&&source_x1!=source_x0)?
                source_x1[11:3]:source_x0[11:3];
    end
    taau_spatial_row_store #(.LANES(6)) input_rows(
        .clk(clk),.write_enable(read_fire&&read_framing),.write_bank(mem_bank),
        .write_address({1'b0,beat_count[7:0]}),.write_data(line_write_data),.write_keep(24'hffffff),
        .read_enable({pixel_issue&&(compute_top||compute_bottom),pixel_issue&&(!compute_top||!compute_bottom)}),
        .read_addresses(line_read_addresses),.read_data0(line_data0),.read_data1(line_data1)
    );
    reg read_valid,tap_valid;
    reg read_top,read_bottom,read_bank,read_last;
    reg [2:0] read_x0,read_x1;
    reg [12:0] read_output_x;
    reg [15:0] read_fx,read_fy,tap_fx,tap_fy;
    reg [31:0] tap_tag;
    reg [47:0] c00,c10,c01,c11;
    wire [191:0] read_line0=read_top?line_data1:line_data0;
    wire [191:0] read_line1=read_bottom?line_data1:line_data0;
    function automatic [47:0] expand(input [23:0] pixel);
        expand={pixel[23:16],8'd0,pixel[15:8],8'd0,pixel[7:0],8'd0};
    endfunction
    always @(posedge clk)begin
        if(rst)begin read_valid<=0;tap_valid<=0;end
        else begin
            read_valid<=pixel_issue;tap_valid<=read_valid&&!fault&&!memory_fault;
            if(pixel_issue)begin
                read_top<=compute_top;read_bottom<=compute_bottom;
                read_x0<=source_x0[2:0];read_x1<=source_x1[2:0];
                read_fx<=fraction_x;read_fy<=compute_fy;
                read_output_x<=issue_x[12:0];read_bank<=compute_bank;read_last<=issue_x==ow-1;
            end
            if(read_valid)begin
                c00<=expand(read_line0[read_x0*24+:24]);c10<=expand(read_line0[read_x1*24+:24]);
                c01<=expand(read_line1[read_x0*24+:24]);c11<=expand(read_line1[read_x1*24+:24]);
                tap_fx<=read_fx;tap_fy<=read_fy;tap_tag<={17'd0,read_last,read_bank,read_output_x};
            end
        end
    end
    wire bil_ready,bil_valid;
    wire [47:0] bil_color;wire [31:0] bil_tag;
    taau_bilinear bilinear(
        .clk(clk),.rst(rst),.in_valid(tap_valid&&state==RUN&&!fault&&!memory_fault),.in_ready(bil_ready),
        .in_c00(c00),.in_c10(c10),.in_c01(c01),.in_c11(c11),.in_fx(tap_fx),.in_fy(tap_fy),.in_tag(tap_tag),
        .out_valid(bil_valid),.out_ready(1'b1),.out_color(bil_color),.out_tag(bil_tag)
    );
    // Eight RGBQ8 pixels occupy twelve32-bit lanes. Byte enables preserve
    // the shared32-bit word between each even/odd48-bit pixel pair.
    reg [383:0] row_write_data;
    reg [47:0] row_write_keep;
    integer pair_lane;
    always @*begin
        row_write_data=0;row_write_keep=0;pair_lane=3*bil_tag[2:1];
        if(!bil_tag[0])begin
            row_write_data[pair_lane*32+:32]=bil_color[31:0];row_write_keep[pair_lane*4+:4]=4'hf;
            row_write_data[(pair_lane+1)*32+:16]=bil_color[47:32];row_write_keep[(pair_lane+1)*4+:4]=4'h3;
        end else begin
            row_write_data[(pair_lane+1)*32+16+:16]=bil_color[15:0];row_write_keep[(pair_lane+1)*4+:4]=4'hc;
            row_write_data[(pair_lane+2)*32+:32]=bil_color[47:16];row_write_keep[(pair_lane+2)*4+:4]=4'hf;
        end
    end
    wire [383:0] row_data0,row_data1;
    wire [8:0] fetch_group=mem_kind==HISTORY_ROW?fetch_count[9:1]:fetch_count[8:0];
    reg fetch_valid,fetch_bank,fetch_half,fetch_history,fetch_last;
    reg [31:0] fetch_keep;
    reg out_valid,out_last;reg [255:0] out_data;reg [31:0] out_keep;
    wire output_advance=!out_valid||s_ready;
    wire [31:0] fetch_remaining=job_bytes-({21'd0,fetch_count}<<5);
    wire launch_fetch=state==RUN&&!fault&&!memory_fault&&mem_state==MEM_ACTIVE&&mem_kind!=INPUT_ROW&&
        output_advance&&({21'd0,fetch_count}<<5)<job_bytes;
    wire [383:0] fetched_group=fetch_bank?row_data1:row_data0;
    taau_spatial_row_store #(.LANES(12)) output_rows(
        .clk(clk),.write_enable(bil_valid&&state==RUN&&!fault&&!memory_fault),.write_bank(bil_tag[13]),
        .write_address(bil_tag[11:3]),.write_data(row_write_data),.write_keep(row_write_keep),
        .read_enable({launch_fetch&&mem_bank,launch_fetch&&!mem_bank}),.read_addresses({12{fetch_group}}),
        .read_data0(row_data0),.read_data1(row_data1)
    );
    function automatic [31:0] xrgb(input [47:0] color);
        reg [16:0] r,g,b;
        begin r={1'b0,color[47:32]}+128;g={1'b0,color[31:16]}+128;b={1'b0,color[15:0]}+128;
            xrgb={8'd0,r[15:8],g[15:8],b[15:8]};end
    endfunction
    reg [255:0] converted;
    always @*begin
        converted=0;
        if(fetch_history)for(integer p=0;p<4;p=p+1)
            converted[p*64+:64]={16'd0,fetched_group[(p+4*fetch_half)*48+:48]};
        else for(integer p=0;p<8;p=p+1)converted[p*32+:32]=xrgb(fetched_group[p*48+:48]);
    end
    assign s_valid=!rst&&!fault&&!memory_fault&&out_valid;
    assign s_data=out_data;assign s_keep=out_keep;assign s_last=out_last;
    // The output skid and BRAM fetch stage freeze together under backpressure.
    always @(posedge clk)begin
        if(rst)begin fetch_valid<=0;out_valid<=0;fetch_count<=0;out_data<=0;out_keep<=0;out_last<=0;end
        else if(!fault&&!memory_fault)begin
            if(mem_state!=MEM_ACTIVE||mem_kind==INPUT_ROW)begin
                fetch_valid<=0;out_valid<=0;fetch_count<=0;
            end else if(output_advance)begin
                out_valid<=fetch_valid;
                if(fetch_valid)begin out_data<=converted;out_keep<=fetch_keep;out_last<=fetch_last;end
                fetch_valid<=launch_fetch;
                if(launch_fetch)begin
                    fetch_bank<=mem_bank;fetch_half<=fetch_count[0];fetch_history<=mem_kind==HISTORY_ROW;
                    fetch_keep<=fetch_remaining>=32?32'hffffffff:32'hffffffff>>(32-fetch_remaining[5:0]);
                    fetch_last<=fetch_remaining<=32;fetch_count<=fetch_count+1'b1;
                end
            end
        end
    end
    task automatic reject(input [3:0] code);
        begin done_error<=code;done_valid<=1;state<=COMPLETE;end
    endtask
    task automatic poison(input [3:0] code);
        begin
            fault<=1;
            if(state!=IDLE&&state!=COMPLETE)begin done_error<=code;done_valid<=1;state<=COMPLETE;end
        end
    endtask
    wire progress=descriptor_fire||read_fire||write_fire||status_fire||pixel_issue||bil_valid;
    wire choose_bank=row_ready[0]&&(!row_ready[1]||row_number[0]<row_number[1])?1'b0:1'b1;
    always @(posedge clk)begin
        if(rst)begin
            state<=IDLE;mem_state<=MEM_IDLE;fault<=0;done_valid<=0;done_id<=0;done_error<=0;done_pixels<=0;
            iw<=0;ih<=0;ow<=0;oh<=0;color_base<=0;color_stride<=0;history_base<=0;history_stride<=0;output_base<=0;output_stride<=0;
            plane<=0;plane_length<=0;plane_end<=0;output_pixels<=0;watchdog<=0;
            line_valid<=0;row_ready<=0;row_history_done<=0;next_y<=0;issue_x<=0;compute_pending<=0;issuing<=0;compute_bank<=0;
            compute_top<=0;compute_bottom<=0;compute_fy<=0;mem_kind<=0;mem_bank<=0;mem_row<=0;mem_base<=0;mem_stride<=0;
            row_offset<=0;job_address<=0;job_bytes<=0;next_tag<=0;job_tag<=0;beat_count<=0;stream_finished<=0;
        end else begin
            if(done_valid&&done_ready)done_valid<=0;
            if(state==IDLE||state==COMPLETE||progress)watchdog<=0;
            else if(!fault)watchdog<=watchdog+1'b1;
            if(!fault)begin
                if(memory_fault)poison(MEMORY_ERROR);
                else if(stray_read||stray_status||(tap_valid&&!bil_ready))poison(MEMORY_PROTOCOL);
                else if(state!=IDLE&&state!=COMPLETE&&!progress&&watchdog>=TIMEOUT_CYCLES-1)poison(MEMORY_TIMEOUT);
                else case(state)
                    IDLE:if(cmd_valid&&cmd_ready)begin
                        done_id<=cmd_id;done_error<=0;done_pixels<=0;
                        iw<=cmd_input_width;ih<=cmd_input_height;ow<=cmd_output_width;oh<=cmd_output_height;
                        color_base<=cmd_color_base;color_stride<=cmd_color_stride;history_base<=cmd_history_base;
                        history_stride<=cmd_history_stride;output_base<=cmd_output_base;output_stride<=cmd_output_stride;
                        line_valid<=0;row_ready<=0;row_history_done<=0;next_y<=0;compute_pending<=0;issuing<=0;state<=META;
                    end
                    META:begin output_pixels<=ow*oh;state<=GEOMETRY;end
                    GEOMETRY:if(iw==0||ih==0||iw>MAX_INPUT_WIDTH||iw>2048||ih>4096||ow==0||oh==0||
                        {1'b0,ow}!={iw,1'b0}||{1'b0,oh}!={ih,1'b0}||output_pixels>4194304)
                        reject(BAD_METADATA);
                        else begin plane<=0;state<=PLANE_MULTIPLY;end
                    PLANE_MULTIPLY:begin plane_length<={32'd0,plane_stride}*{50'd0,plane_height};state<=PLANE_END;end
                    PLANE_END:begin plane_end<={32'd0,plane_base}+plane_length;state<=PLANE_CHECK;end
                    PLANE_CHECK:if(plane_base[4:0]!=0||plane_stride[4:0]!=0||plane_stride<plane_padded_bytes||
                        plane_end>{31'd0,MEMORY_BYTES}||plane_end>64'h80000000)
                        reject(BAD_LAYOUT);
                        else begin
                            ends[plane]<=plane_end;
                            if(plane==2)state<=OVERLAP;else begin plane<=plane+1'b1;state<=PLANE_MULTIPLY;end
                        end
                    OVERLAP:if(({32'd0,color_base}<ends[1]&&{32'd0,history_base}<ends[0])||
                        ({32'd0,color_base}<ends[2]&&{32'd0,output_base}<ends[0])||
                        ({32'd0,history_base}<ends[2]&&{32'd0,output_base}<ends[1]))reject(BAD_LAYOUT);
                        else begin mem_state<=MEM_IDLE;state<=RUN;end
                    RUN:begin
                        if(!compute_pending&&next_y<oh&&top_present&&bottom_present&&row_slot_free)begin
                            compute_pending<=1;issuing<=1;issue_x<=0;compute_bank<=next_y[0];
                            compute_top<=desired_y0[0];compute_bottom<=desired_y1[0];compute_fy<=fraction_y;
                            row_number[next_y[0]]<=next_y;
                        end
                        if(pixel_issue)begin
                            if(issue_x==ow-1)issuing<=0;else issue_x<=issue_x+1'b1;
                        end
                        if(bil_valid)begin
                            if(!compute_pending||bil_tag[13]!=compute_bank||row_ready[bil_tag[13]])poison(MEMORY_PROTOCOL);
                            else if(bil_tag[14])begin
                                row_ready[compute_bank]<=1;row_history_done[compute_bank]<=0;
                                compute_pending<=0;next_y<=next_y+1'b1;
                            end
                        end
                        case(mem_state)
                            MEM_IDLE:begin
                                if(!compute_pending&&next_y<oh&&(!top_present||!bottom_present))begin
                                    mem_kind<=INPUT_ROW;mem_row<=!top_present?desired_y0:desired_y1;
                                    mem_bank<=!top_present?desired_y0[0]:desired_y1[0];
                                    line_valid[!top_present?desired_y0[0]:desired_y1[0]]<=0;
                                    mem_base<=color_base;mem_stride<=color_stride;job_bytes<={16'd0,iw,2'b0};mem_state<=MEM_MULTIPLY;
                                end else if(|row_ready)begin
                                    mem_kind<=row_history_done[choose_bank]?OUTPUT_ROW:HISTORY_ROW;
                                    mem_bank<=choose_bank;mem_row<=row_number[choose_bank];
                                    mem_base<=row_history_done[choose_bank]?output_base:history_base;
                                    mem_stride<=row_history_done[choose_bank]?output_stride:history_stride;
                                    job_bytes<=row_history_done[choose_bank]?{16'd0,ow,2'b0}:{15'd0,ow,3'b0};mem_state<=MEM_MULTIPLY;
                                end else if(next_y==oh&&!compute_pending)begin done_error<=OK;done_valid<=1;state<=COMPLETE;end
                            end
                            MEM_MULTIPLY:begin row_offset<={50'd0,mem_row}*{32'd0,mem_stride};mem_state<=MEM_ADDRESS;end
                            MEM_ADDRESS:begin job_address<=mem_base+row_offset[31:0];job_tag<=next_tag;mem_state<=MEM_DESCRIPTOR;end
                            MEM_DESCRIPTOR:if(descriptor_fire)begin
                                mem_state<=MEM_ACTIVE;next_tag<=next_tag+1'b1;beat_count<=0;stream_finished<=0;
                            end
                            MEM_ACTIVE:begin
                                if(read_fire)begin
                                    if(!read_framing)poison(MEMORY_PROTOCOL);
                                    else begin beat_count<=beat_count+1'b1;if(expected_last)stream_finished<=1;end
                                end
                                if(write_fire)begin beat_count<=beat_count+1'b1;if(s_last)stream_finished<=1;end
                                if(status_fire)begin
                                    if(status_tag!=job_tag)poison(MEMORY_PROTOCOL);
                                    else if(status_code!=0)poison(MEMORY_ERROR);
                                    else if(status_bytes!=job_bytes||!(stream_finished||last_fire))poison(MEMORY_PROTOCOL);
                                    else begin
                                        mem_state<=MEM_IDLE;
                                        if(mem_kind==INPUT_ROW)begin line_number[mem_bank]<=mem_row;line_valid[mem_bank]<=1;end
                                        else if(mem_kind==HISTORY_ROW)row_history_done[mem_bank]<=1;
                                        else begin row_ready[mem_bank]<=0;row_history_done[mem_bank]<=0;done_pixels<=done_pixels+ow;end
                                    end
                                end
                            end
                            default:poison(MEMORY_PROTOCOL);
                        endcase
                    end
                    COMPLETE:if(done_valid&&done_ready)state<=IDLE;
                    default:poison(MEMORY_PROTOCOL);
                endcase
            end
        end
    end
endmodule
