// Passive board-clock observer. A single in-place bank freezes after a frame;
// it never drives an engine/memory handshake. No CDC, shadow bank or history RAM.
module taau_perf_counters #(
    parameter integer COUNTER_BITS=32,
    parameter integer STREAM_MEMORY=0
)(
    input wire clk,rst,
    input wire frame_start,engine_start,engine_done,frame_done,frame_error,cancel,
    input wire [63:0] frame_id,
    input wire [31:0] frame_sequence,
    input wire engine_req_valid,engine_req_ready,engine_req_write,
    input wire engine_rsp_valid,engine_rsp_ready,
    input wire backend_req_valid,backend_req_ready,backend_req_write,
    input wire backend_rsp_valid,backend_rsp_ready,
    input wire cache_clear_busy,
    // Optional source-stream observations. Stall has priority over wait in the
    // engine cycle partition. Counts retain logical 64-bit word units, while
    // backend totals describe source acceptance, not physical DDR commands.
    input wire stream_stall,stream_wait,
    input wire [2:0] stream_read_words,stream_write_words,
    input wire [4:0] read_index,
    output reg [31:0] read_data,
    output wire complete
);
    localparam [COUNTER_BITS-1:0] COUNTER_MAX={COUNTER_BITS{1'b1}};
    reg [COUNTER_BITS-1:0] counts[0:11];
    reg [63:0] captured_id;
    reg [31:0] captured_sequence;
    // [0] valid frozen record, [1] complete, [2] error, [3] canceled.
    reg [3:0] status;
    reg overflow,frame_active,engine_active,engine_seen;
    reg engine_pending,backend_pending;
    wire engine_req_fire=engine_req_valid&&engine_req_ready;
    wire engine_rsp_fire=engine_rsp_valid&&engine_rsp_ready;
    wire backend_req_fire=backend_req_valid&&backend_req_ready;
    wire backend_rsp_fire=backend_rsp_valid&&backend_rsp_ready;
    wire engine_req_stall=STREAM_MEMORY?stream_stall:engine_req_valid&&!engine_req_ready;
    wire engine_rsp_wait=STREAM_MEMORY?stream_wait:engine_pending&&!engine_rsp_valid;
    wire [11:0] increment={
        !engine_seen&&cache_clear_busy,
        backend_req_fire&&backend_req_write,
        backend_req_fire&&!backend_req_write,
        engine_active&&engine_req_fire&&engine_req_write,
        engine_active&&engine_req_fire&&!engine_req_write,
        STREAM_MEMORY?stream_wait:backend_pending&&!backend_rsp_valid,
        STREAM_MEMORY?stream_stall:backend_req_valid&&!backend_req_ready,
        engine_active&&!engine_req_stall&&!engine_rsp_wait,
        engine_active&&!engine_req_stall&&engine_rsp_wait,
        engine_active&&engine_req_stall,
        engine_active,
        1'b1};
    reg [2:0] amount[0:11];
    integer amount_index;
    always @*begin
        for(amount_index=0;amount_index<12;amount_index=amount_index+1)
            amount[amount_index]={2'd0,increment[amount_index]};
        if(STREAM_MEMORY)begin
            amount[7]=engine_active?stream_read_words:3'd0;
            amount[8]=engine_active?stream_write_words:3'd0;
            amount[9]=stream_read_words;
            amount[10]=stream_write_words;
        end
    end
    integer i;
    reg [32:0] incremented;
    assign complete=status==4'b0011&&!frame_active;
    always @* begin
        case(read_index)
            0:read_data=32'h31465054;
            1:read_data=32'd1;
            2:read_data={27'd0,overflow,status};
            3:read_data=32'd50000000;
            4:read_data=captured_id[31:0];
            5:read_data=captured_id[63:32];
            6:read_data=captured_sequence;
            7:read_data=32'd12;
            8,9,10,11,12,13,14,15,16,17,18,19:
                read_data={{(32-COUNTER_BITS){1'b0}},counts[read_index-5'd8]};
            default:read_data=32'd0;
        endcase
    end
    // Cycles are edges AFTER each accepted start, THROUGH its finish edge.
    // A start edge is not counted. The actual engine has no request on cmd-fire.
    // Backend waits overlap engine waits; only engine counters2/3/4 partition1.
    always @(posedge clk) begin
        if(rst)begin
            for(i=0;i<12;i=i+1)counts[i]<=0;
            captured_id<=0;captured_sequence<=0;status<=0;overflow<=0;
            frame_active<=0;engine_active<=0;engine_seen<=0;
            engine_pending<=0;backend_pending<=0;
        end else if(frame_start)begin
            for(i=0;i<12;i=i+1)counts[i]<=0;
            captured_id<=frame_id;captured_sequence<=frame_sequence;
            status<=0;overflow<=0;frame_active<=1;engine_active<=engine_start;
            engine_seen<=engine_start;engine_pending<=0;backend_pending<=0;
        end else if(frame_active)begin
            for(i=0;i<12;i=i+1)if(amount[i]!=0)begin
                incremented={1'b0,counts[i]}+{30'd0,amount[i]};
                if(incremented>COUNTER_MAX)begin counts[i]<=COUNTER_MAX;overflow<=1;end
                else counts[i]<=incremented[COUNTER_BITS-1:0];
            end
            if(engine_start)begin engine_active<=1;engine_seen<=1;end
            if(engine_active)begin
                case({engine_req_fire,engine_rsp_fire})
                    2'b10:engine_pending<=1;
                    2'b01:engine_pending<=0;
                    default:begin end
                endcase
            end
            case({backend_req_fire,backend_rsp_fire})
                2'b10:backend_pending<=1;
                2'b01:backend_pending<=0;
                default:begin end
            endcase
            if(engine_done)engine_active<=0;
            if(frame_error||cancel)begin
                frame_active<=0;engine_active<=0;
                status<={cancel,frame_error,1'b0,1'b1};
            end else if(frame_done)begin
                frame_active<=0;engine_active<=0;status<=4'b0011;
            end
        end
    end
endmodule
