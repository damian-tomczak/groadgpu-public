// Local mailbox width adapter. The engine's scalar control/payload interface is
// retained; only complete immutable3072B packet storage uses256-bit rows.
module taau_read_batch_payload_adapter(
    input wire clk,rst,transport_reset,command_start,
    input wire [9:0] word_read_addr,
    output wire [31:0] word_read_data,
    output wire [7:0] row_read_addr,
    input wire [255:0] row_read_data,
    input wire word_write_enable,
    input wire [9:0] word_write_addr,
    input wire [31:0] word_write_data,
    input wire backend_done_valid,
    output wire row_write_enable,
    output wire [7:0] row_write_addr,
    output reg [255:0] row_write_data,
    output wire fault
);
    reg [2:0] read_lane;
    reg [255:0] partial_row;
    reg [6:0] partial_address;
    reg pending;
    reg fault_latched;
    reg [9:0] expected_word;
    wire bad_word=word_write_enable&&(word_write_addr>10'd751||word_write_addr!=expected_word||
        (pending&&partial_address!=word_write_addr[9:3]));
    assign fault=fault_latched||bad_word;
    assign row_read_addr={1'b0,word_read_addr[9:3]};
    // Match the packet RAM's synchronous row output with its word lane.
    always @(posedge clk)read_lane<=word_read_addr[2:0];
    assign word_read_data=row_read_data[read_lane*32+:32];
    always @*begin
        row_write_data=pending?partial_row:256'd0;
        if(word_write_enable)row_write_data[word_write_addr[2:0]*32+:32]=word_write_data;
    end
    assign row_write_enable=!rst&&!transport_reset&&!fault&&
        ((word_write_enable&&(word_write_addr[2:0]==7||backend_done_valid))||
         (!word_write_enable&&backend_done_valid&&pending));
    assign row_write_addr=word_write_enable?{1'b0,word_write_addr[9:3]}:{1'b0,partial_address};
    always @(posedge clk)begin
        if(rst)begin partial_row<=0;partial_address<=0;pending<=0;expected_word<=0;fault_latched<=0;end
        else if(transport_reset||command_start)begin partial_row<=0;partial_address<=0;pending<=0;expected_word<=0;end
        else if(word_write_enable)begin
            if(bad_word)fault_latched<=1;
            expected_word<=expected_word+1'b1;
            if(word_write_addr[2:0]==7||backend_done_valid)begin partial_row<=0;pending<=0;end
            else begin partial_row<=row_write_data;partial_address<=word_write_addr[9:3];pending<=1;end
        end else if(backend_done_valid)begin partial_row<=0;pending<=0;end
    end
endmodule
