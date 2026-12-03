// Typed completion fixture for the private READ prefetch tests only. It accepts
// the real backend/history public frame handshake and completes without memory
// traffic. Image filtering is covered separately by the real-engine suite.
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
    reg running;
    assign cmd_ready=!rst&&!running&&!done_valid&&!memory_fault;
    assign busy=running||done_valid;
    assign desc_valid=0;assign desc_write=0;assign desc_addr=0;assign desc_bytes=0;assign desc_tag=0;
    assign s_valid=0;assign s_data=0;assign s_keep=0;assign s_last=0;
    assign m_ready=0;assign status_ready=0;
    always @(posedge clk)begin
        if(rst)begin running<=0;done_valid<=0;done_id<=0;done_error<=0;done_pixels<=0;fault<=0;end
        else begin
            if(done_valid&&done_ready)done_valid<=0;
            if(cmd_valid&&cmd_ready)begin
                if(cmd_input_width!=640||cmd_input_height!=360||cmd_output_width!=1280||cmd_output_height!=720)
                    $fatal(1,"fixture received unsupported geometry");
                running<=1;done_id<=cmd_id;
            end
            if(running)begin running<=0;done_valid<=1;done_error<=0;done_pixels<=1280*720;end
            if(memory_fault)fault<=1;
        end
    end
endmodule
