// Passive immutable terminal bank publication; no output controls DDR/PCIe.
// Held source bundle+2FF token+settle is a functional CDC protocol only.
module pcie_ddr_pair_capture (
    input wire ref_clk, rst_n, app_clk,
    input wire source_closed,
    input wire [4607:0] source_records,
    input wire [127:0] source_summary,
    output wire [511:0] pair_pages
);
    // app_clk is documented as the source domain; all source data is held by
    // the producer after source_closed until the shared board reset.
    (* ASYNC_REG="TRUE" *) reg closed_meta=0, closed_sync=0;
    reg settle_pending=0, valid_ref=0;
    reg [4607:0] received_records=0;
    reg [127:0] received_summary=0;
    reg [3:0] page_index=0;
    always @(posedge ref_clk or negedge rst_n)begin
        if(!rst_n)begin
            closed_meta<=0;closed_sync<=0;settle_pending<=0;valid_ref<=0;
            received_records<=0;received_summary<=0;page_index<=0;
        end else begin
            closed_meta<=source_closed;closed_sync<=closed_meta;
            if(!valid_ref && closed_sync)begin
                if(settle_pending)begin
                    received_records<=source_records;received_summary<=source_summary;
                    valid_ref<=1;
                end else settle_pending<=1;
            end
            if(valid_ref)page_index<=page_index==11 ? 4'd0 : page_index+1'b1;
        end
    end
    wire [767:0] record_value=received_records[(page_index>>1)*768+:768];
    wire [447:0] body=page_index[0] ? {received_summary,record_value[767:448]} : record_value[447:0];
    wire [31:0] header={8'd1,4'd0,page_index,12'd0,
        valid_ref&&received_summary[120],valid_ref&&received_summary[121],closed_sync,valid_ref};
    assign pair_pages={valid_ref ? body : 448'd0,header,32'h44505031};
endmodule
