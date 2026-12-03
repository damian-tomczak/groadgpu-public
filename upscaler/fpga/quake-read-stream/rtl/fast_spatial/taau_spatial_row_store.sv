// Two independently owned row banks. Each lane is an explicit SDPB32;
// a lane may read a different group to cover the pixel7/pixel8 boundary.
module taau_spatial_row_store #(parameter integer LANES=6)(
    input wire clk,write_enable,write_bank,
    input wire [8:0] write_address,
    input wire [LANES*32-1:0] write_data,
    input wire [LANES*4-1:0] write_keep,
    input wire [1:0] read_enable,
    input wire [LANES*9-1:0] read_addresses,
    output wire [LANES*32-1:0] read_data0,read_data1
);
    genvar bank,lane;
    generate for(bank=0;bank<2;bank=bank+1)begin: banks
        for(lane=0;lane<LANES;lane=lane+1)begin: lanes
            wire [31:0] value;
            taau_spatial_sdpb32 storage(
                .clk(clk),.write_enable(write_enable&&write_bank==bank&&(|write_keep[lane*4+:4])),
                .write_address(write_address),.write_data(write_data[lane*32+:32]),
                .write_keep(write_keep[lane*4+:4]),.read_enable(read_enable[bank]),
                .read_address(read_addresses[lane*9+:9]),.read_data(value)
            );
            if(bank==0)assign read_data0[lane*32+:32]=value;
            else assign read_data1[lane*32+:32]=value;
        end
    end endgenerate
endmodule
