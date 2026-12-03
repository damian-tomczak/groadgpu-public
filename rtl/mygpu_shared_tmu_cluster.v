`timescale 1ns / 1ps

module mygpu_shared_tmu_cluster #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128
) (
    input wire clk,
    input wire resetn,
    input wire flush,

    input wire [3:0] lane_req_valid,
    output wire [3:0] lane_req_ready,
    input wire [511:0] lane_texture_descriptor,
    input wire [127:0] lane_req_u0,
    input wire [127:0] lane_req_v0,
    input wire [127:0] lane_req_u1,
    input wire [127:0] lane_req_v1,
    input wire [127:0] lane_req_u2,
    input wire [127:0] lane_req_v2,
    input wire [127:0] lane_req_u3,
    input wire [127:0] lane_req_v3,

    output wire [3:0] lane_rsp_valid,
    output wire [3:0] lane_rsp_error,
    output wire [127:0] lane_rsp_texel0,
    output wire [127:0] lane_rsp_texel1,
    output wire [127:0] lane_rsp_texel2,
    output wire [127:0] lane_rsp_texel3,
    output wire [127:0] lane_rsp_debug,

    output wire tmu0_mem_read_req,
    output wire [ADDR_WIDTH-1:0] tmu0_mem_read_addr,
    input wire tmu0_mem_read_grant,
    input wire [DATA_WIDTH-1:0] tmu0_mem_read_rdata,
    input wire [1:0] tmu0_mem_read_rresp,
    input wire tmu0_mem_read_rvalid,
    output wire tmu0_mem_read_rready,

    output wire tmu1_mem_read_req,
    output wire [ADDR_WIDTH-1:0] tmu1_mem_read_addr,
    input wire tmu1_mem_read_grant,
    input wire [DATA_WIDTH-1:0] tmu1_mem_read_rdata,
    input wire [1:0] tmu1_mem_read_rresp,
    input wire tmu1_mem_read_rvalid,
    output wire tmu1_mem_read_rready,

    output wire tmu2_mem_read_req,
    output wire [ADDR_WIDTH-1:0] tmu2_mem_read_addr,
    input wire tmu2_mem_read_grant,
    input wire [DATA_WIDTH-1:0] tmu2_mem_read_rdata,
    input wire [1:0] tmu2_mem_read_rresp,
    input wire tmu2_mem_read_rvalid,
    output wire tmu2_mem_read_rready,

    output wire tmu3_mem_read_req,
    output wire [ADDR_WIDTH-1:0] tmu3_mem_read_addr,
    input wire tmu3_mem_read_grant,
    input wire [DATA_WIDTH-1:0] tmu3_mem_read_rdata,
    input wire [1:0] tmu3_mem_read_rresp,
    input wire tmu3_mem_read_rvalid,
    output wire tmu3_mem_read_rready,

    output wire [31:0] debug_hits,
    output wire [31:0] debug_misses,
    output wire [31:0] debug_fills,
    output wire [31:0] debug_flushes
);

    wire [3:0] tmu_req_ready;
    wire [3:0] tmu_rsp_valid;
    wire [3:0] tmu_rsp_error;
    wire [127:0] tmu_rsp_texel0;
    wire [127:0] tmu_rsp_texel1;
    wire [127:0] tmu_rsp_texel2;
    wire [127:0] tmu_rsp_texel3;
    wire [127:0] tmu_rsp_debug;

    wire [3:0] tmu_mem_read_req;
    wire [4*ADDR_WIDTH-1:0] tmu_mem_read_addr;
    wire [3:0] tmu_mem_read_grant = {
        tmu3_mem_read_grant, tmu2_mem_read_grant,
        tmu1_mem_read_grant, tmu0_mem_read_grant
    };
    wire [4*DATA_WIDTH-1:0] tmu_mem_read_rdata = {
        tmu3_mem_read_rdata, tmu2_mem_read_rdata,
        tmu1_mem_read_rdata, tmu0_mem_read_rdata
    };
    wire [7:0] tmu_mem_read_rresp = {
        tmu3_mem_read_rresp, tmu2_mem_read_rresp,
        tmu1_mem_read_rresp, tmu0_mem_read_rresp
    };
    wire [3:0] tmu_mem_read_rvalid = {
        tmu3_mem_read_rvalid, tmu2_mem_read_rvalid,
        tmu1_mem_read_rvalid, tmu0_mem_read_rvalid
    };
    wire [3:0] tmu_mem_read_rready;

    wire [127:0] tmu_debug_hits;
    wire [127:0] tmu_debug_misses;
    wire [127:0] tmu_debug_fills;
    wire [127:0] tmu_debug_flushes;
    wire [127:0] tmu_debug_mshr_allocations;
    wire [127:0] tmu_debug_mshr_coalesces;
    wire [127:0] tmu_debug_hit_under_miss_cycles;
    wire [127:0] tmu_debug_mshr_max_occupancy;

    assign lane_req_ready = tmu_req_ready;
    assign lane_rsp_valid = tmu_rsp_valid;
    assign lane_rsp_error = tmu_rsp_error;
    assign lane_rsp_texel0 = tmu_rsp_texel0;
    assign lane_rsp_texel1 = tmu_rsp_texel1;
    assign lane_rsp_texel2 = tmu_rsp_texel2;
    assign lane_rsp_texel3 = tmu_rsp_texel3;
    assign lane_rsp_debug = tmu_rsp_debug;

    assign tmu0_mem_read_req = tmu_mem_read_req[0];
    assign tmu0_mem_read_addr = tmu_mem_read_addr[ADDR_WIDTH-1:0];
    assign tmu0_mem_read_rready = tmu_mem_read_rready[0];
    assign tmu1_mem_read_req = tmu_mem_read_req[1];
    assign tmu1_mem_read_addr = tmu_mem_read_addr[2*ADDR_WIDTH-1:ADDR_WIDTH];
    assign tmu1_mem_read_rready = tmu_mem_read_rready[1];
    assign tmu2_mem_read_req = tmu_mem_read_req[2];
    assign tmu2_mem_read_addr =
        tmu_mem_read_addr[3*ADDR_WIDTH-1:2*ADDR_WIDTH];
    assign tmu2_mem_read_rready = tmu_mem_read_rready[2];
    assign tmu3_mem_read_req = tmu_mem_read_req[3];
    assign tmu3_mem_read_addr =
        tmu_mem_read_addr[4*ADDR_WIDTH-1:3*ADDR_WIDTH];
    assign tmu3_mem_read_rready = tmu_mem_read_rready[3];

    assign debug_hits = tmu_debug_hits[31:0] +
        tmu_debug_hits[63:32] + tmu_debug_hits[95:64] +
        tmu_debug_hits[127:96];
    assign debug_misses = tmu_debug_misses[31:0] +
        tmu_debug_misses[63:32] + tmu_debug_misses[95:64] +
        tmu_debug_misses[127:96];
    assign debug_fills = tmu_debug_fills[31:0] +
        tmu_debug_fills[63:32] + tmu_debug_fills[95:64] +
        tmu_debug_fills[127:96];
    assign debug_flushes = tmu_debug_flushes[31:0] +
        tmu_debug_flushes[63:32] + tmu_debug_flushes[95:64] +
        tmu_debug_flushes[127:96];

    genvar tmu_index;
    generate
        for (tmu_index = 0; tmu_index < 4; tmu_index = tmu_index + 1) begin : tmu
            wire [127:0] descriptor =
                lane_texture_descriptor[tmu_index*128 +: 128];
            wire descriptor_indexed = descriptor[127];
            wire [ADDR_WIDTH-1:0] descriptor_base =
                descriptor[ADDR_WIDTH-1:0];

            mygpu_texture_cache #(
                .ADDR_WIDTH(ADDR_WIDTH),
                .DATA_WIDTH(DATA_WIDTH),
                .CACHE_INDEX_WIDTH(10)
            ) cache (
                .clk(clk),
                .resetn(resetn),
                .flush(flush),
                .texture_base_addr(descriptor_base +
                    (descriptor_indexed ? 64'd1024 : 64'd0)),
                .texture_indexed(descriptor_indexed),
                .texture_palette_base_addr(descriptor_base),
                .texture_palette_key(descriptor[126:112]),
                .texture_width({16'd0, descriptor[79:64]}),
                .texture_height({16'd0, descriptor[95:80]}),
                .texture_stride_bytes(
                    (({16'd0, descriptor[79:64]} + 32'd3) >> 2) <<
                        (descriptor_indexed ? 4 : 6)),
                .texture_mip_level_count(descriptor[103:96]),
                .texture_min_filter(descriptor[106:104]),
                .texture_mag_filter_linear(descriptor[107]),
                .texture_wrap_s(descriptor[109:108]),
                .texture_wrap_t(descriptor[111:110]),
                .req_valid(lane_req_valid[tmu_index]),
                .req_ready(tmu_req_ready[tmu_index]),
                .req_fast_nearest(
                    descriptor[106:104] == 3'd0 &&
                    !descriptor[107] &&
                    descriptor[109:108] == 2'd0 &&
                    descriptor[111:110] == 2'd0),
                .req_u0(lane_req_u0[tmu_index*32 +: 32]),
                .req_v0(lane_req_v0[tmu_index*32 +: 32]),
                .req_u1(lane_req_u1[tmu_index*32 +: 32]),
                .req_v1(lane_req_v1[tmu_index*32 +: 32]),
                .req_u2(lane_req_u2[tmu_index*32 +: 32]),
                .req_v2(lane_req_v2[tmu_index*32 +: 32]),
                .req_u3(lane_req_u3[tmu_index*32 +: 32]),
                .req_v3(lane_req_v3[tmu_index*32 +: 32]),
                .rsp_valid(tmu_rsp_valid[tmu_index]),
                .rsp_error(tmu_rsp_error[tmu_index]),
                .rsp_texel0(tmu_rsp_texel0[tmu_index*32 +: 32]),
                .rsp_texel1(tmu_rsp_texel1[tmu_index*32 +: 32]),
                .rsp_texel2(tmu_rsp_texel2[tmu_index*32 +: 32]),
                .rsp_texel3(tmu_rsp_texel3[tmu_index*32 +: 32]),
                .rsp_debug(tmu_rsp_debug[tmu_index*32 +: 32]),
                .mem_read_req(tmu_mem_read_req[tmu_index]),
                .mem_read_addr(
                    tmu_mem_read_addr[tmu_index*ADDR_WIDTH +: ADDR_WIDTH]),
                .mem_read_grant(tmu_mem_read_grant[tmu_index]),
                .mem_read_rdata(
                    tmu_mem_read_rdata[tmu_index*DATA_WIDTH +: DATA_WIDTH]),
                .mem_read_rresp(tmu_mem_read_rresp[tmu_index*2 +: 2]),
                .mem_read_rvalid(tmu_mem_read_rvalid[tmu_index]),
                .mem_read_rready(tmu_mem_read_rready[tmu_index]),
                .debug_hits(tmu_debug_hits[tmu_index*32 +: 32]),
                .debug_misses(tmu_debug_misses[tmu_index*32 +: 32]),
                .debug_fills(tmu_debug_fills[tmu_index*32 +: 32]),
                .debug_flushes(tmu_debug_flushes[tmu_index*32 +: 32]),
                .debug_mshr_allocations(
                    tmu_debug_mshr_allocations[tmu_index*32 +: 32]),
                .debug_mshr_coalesces(
                    tmu_debug_mshr_coalesces[tmu_index*32 +: 32]),
                .debug_hit_under_miss_cycles(
                    tmu_debug_hit_under_miss_cycles[tmu_index*32 +: 32]),
                .debug_mshr_max_occupancy(
                    tmu_debug_mshr_max_occupancy[tmu_index*32 +: 32])
            );
        end
    endgenerate

endmodule
