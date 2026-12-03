`timescale 1ns / 1ps

module mygpu_raster_core #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer S_AXI_ID_WIDTH = 6,
    parameter integer M_AXI_ID_WIDTH = 4,
    parameter integer GPU_CLOCK_HZ = 125000000,
    parameter integer TMU_CLOCK_HZ = 150000000,
    parameter integer FURY_PROFILE = 0,
    parameter integer CORRUPTION_DIAGNOSTICS = 0
) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 S_AXI_ACLK CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF S_AXI, ASSOCIATED_RESET s_axi_aresetn" *)
    input wire s_axi_aclk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 S_AXI_ARESETN RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input wire s_axi_aresetn,

    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 GPU_CLK CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF M_AXI, ASSOCIATED_RESET gpu_resetn" *)
    input wire gpu_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 GPU_RESETN RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input wire gpu_resetn,

    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 TMU_CLK CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_RESET tmu_resetn" *)
    input wire tmu_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 TMU_RESETN RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input wire tmu_resetn,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWID" *)
    input wire [S_AXI_ID_WIDTH-1:0] s_axi_awid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWADDR" *)
    input wire [ADDR_WIDTH-1:0] s_axi_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWLEN" *)
    input wire [7:0] s_axi_awlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWSIZE" *)
    input wire [2:0] s_axi_awsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWBURST" *)
    input wire [1:0] s_axi_awburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWLOCK" *)
    input wire s_axi_awlock,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWCACHE" *)
    input wire [3:0] s_axi_awcache,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWPROT" *)
    input wire [2:0] s_axi_awprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWQOS" *)
    input wire [3:0] s_axi_awqos,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWVALID" *)
    input wire s_axi_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWREADY" *)
    output wire s_axi_awready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WDATA" *)
    input wire [DATA_WIDTH-1:0] s_axi_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WSTRB" *)
    input wire [(DATA_WIDTH/8)-1:0] s_axi_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WLAST" *)
    input wire s_axi_wlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WVALID" *)
    input wire s_axi_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WREADY" *)
    output wire s_axi_wready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BID" *)
    output wire [S_AXI_ID_WIDTH-1:0] s_axi_bid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BRESP" *)
    output wire [1:0] s_axi_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BVALID" *)
    output wire s_axi_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BREADY" *)
    input wire s_axi_bready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARID" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME S_AXI, DATA_WIDTH 128, PROTOCOL AXI4, ID_WIDTH 6, ADDR_WIDTH 64, HAS_BURST 1, HAS_LOCK 1, HAS_PROT 1, HAS_CACHE 1, HAS_QOS 1, HAS_REGION 0, HAS_WSTRB 1, HAS_BRESP 1, HAS_RRESP 1, SUPPORTS_NARROW_BURST 1, READ_WRITE_MODE READ_WRITE" *)
    input wire [S_AXI_ID_WIDTH-1:0] s_axi_arid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARADDR" *)
    input wire [ADDR_WIDTH-1:0] s_axi_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARLEN" *)
    input wire [7:0] s_axi_arlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARSIZE" *)
    input wire [2:0] s_axi_arsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARBURST" *)
    input wire [1:0] s_axi_arburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARLOCK" *)
    input wire s_axi_arlock,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARCACHE" *)
    input wire [3:0] s_axi_arcache,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARPROT" *)
    input wire [2:0] s_axi_arprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARQOS" *)
    input wire [3:0] s_axi_arqos,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARVALID" *)
    input wire s_axi_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARREADY" *)
    output wire s_axi_arready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RID" *)
    output wire [S_AXI_ID_WIDTH-1:0] s_axi_rid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RDATA" *)
    output wire [DATA_WIDTH-1:0] s_axi_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RRESP" *)
    output wire [1:0] s_axi_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RLAST" *)
    output wire s_axi_rlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RVALID" *)
    output wire s_axi_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RREADY" *)
    input wire s_axi_rready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWID" *)
    output wire [M_AXI_ID_WIDTH-1:0] m_axi_awid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWADDR" *)
    output wire [ADDR_WIDTH-1:0] m_axi_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWLEN" *)
    output wire [7:0] m_axi_awlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWSIZE" *)
    output wire [2:0] m_axi_awsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWBURST" *)
    output wire [1:0] m_axi_awburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWLOCK" *)
    output wire m_axi_awlock,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWCACHE" *)
    output wire [3:0] m_axi_awcache,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWPROT" *)
    output wire [2:0] m_axi_awprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWQOS" *)
    output wire [3:0] m_axi_awqos,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWVALID" *)
    output wire m_axi_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI AWREADY" *)
    input wire m_axi_awready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WDATA" *)
    output wire [DATA_WIDTH-1:0] m_axi_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WSTRB" *)
    output wire [(DATA_WIDTH/8)-1:0] m_axi_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WLAST" *)
    output wire m_axi_wlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WVALID" *)
    output wire m_axi_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI WREADY" *)
    input wire m_axi_wready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BID" *)
    input wire [M_AXI_ID_WIDTH-1:0] m_axi_bid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BRESP" *)
    input wire [1:0] m_axi_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BVALID" *)
    input wire m_axi_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI BREADY" *)
    output wire m_axi_bready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARID" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME M_AXI, DATA_WIDTH 128, PROTOCOL AXI4, ID_WIDTH 4, ADDR_WIDTH 64, HAS_BURST 1, HAS_LOCK 1, HAS_PROT 1, HAS_CACHE 1, HAS_QOS 1, HAS_REGION 0, HAS_WSTRB 1, HAS_BRESP 1, HAS_RRESP 1, SUPPORTS_NARROW_BURST 1, READ_WRITE_MODE READ_WRITE" *)
    output wire [M_AXI_ID_WIDTH-1:0] m_axi_arid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARADDR" *)
    output wire [ADDR_WIDTH-1:0] m_axi_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARLEN" *)
    output wire [7:0] m_axi_arlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARSIZE" *)
    output wire [2:0] m_axi_arsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARBURST" *)
    output wire [1:0] m_axi_arburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARLOCK" *)
    output wire m_axi_arlock,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARCACHE" *)
    output wire [3:0] m_axi_arcache,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARPROT" *)
    output wire [2:0] m_axi_arprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARQOS" *)
    output wire [3:0] m_axi_arqos,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARVALID" *)
    output wire m_axi_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI ARREADY" *)
    input wire m_axi_arready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RID" *)
    input wire [M_AXI_ID_WIDTH-1:0] m_axi_rid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RDATA" *)
    input wire [DATA_WIDTH-1:0] m_axi_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RRESP" *)
    input wire [1:0] m_axi_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RLAST" *)
    input wire m_axi_rlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RVALID" *)
    input wire m_axi_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI RREADY" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME M_AXI, DATA_WIDTH 128, PROTOCOL AXI4, ID_WIDTH 4, ADDR_WIDTH 64, HAS_BURST 1, HAS_LOCK 1, HAS_PROT 1, HAS_CACHE 1, HAS_QOS 1, HAS_REGION 0, HAS_WSTRB 1, HAS_BRESP 1, HAS_RRESP 1, SUPPORTS_NARROW_BURST 1, READ_WRITE_MODE READ_WRITE" *)
    output wire m_axi_rready
);

    // Terminate the protected BD reset at a small local release pipeline.
    // Its final fabric register can be replicated next to 400 MHz consumers,
    // avoiding a device-wide synchronous-reset timing net.
    reg gpu_reset_release_q;
    (* max_fanout = 64 *) reg gpu_resetn_local_q;
    wire gpu_resetn_local = gpu_resetn_local_q;

    always @(posedge gpu_clk) begin
        if (!gpu_resetn) begin
            gpu_reset_release_q <= 1'b0;
            gpu_resetn_local_q <= 1'b0;
        end else begin
            gpu_reset_release_q <= 1'b1;
            gpu_resetn_local_q <= gpu_reset_release_q;
        end
    end

    // Native render sizes are a GROAD extension of the Fury raster pipeline.
    // Keep physical rows tile-aligned, but present only active image rows.
    // The host scales the chosen render image to the independent window size.
    localparam integer FB_WIDTH = 1600;
    localparam integer FB_HEIGHT = 912;
    localparam integer FB_ACTIVE_HEIGHT = 900;
    localparam integer FB_STRIDE_BYTES = 6400;
    localparam integer PRESENT_WIDTH = 1600;
    localparam integer PRESENT_HEIGHT = 900;
    localparam integer PRESENT_STRIDE_BYTES = 6400;
    localparam integer STRB_WIDTH = DATA_WIDTH / 8;
    localparam integer HW_BATCH_MAX_TRIANGLES = 256;
    localparam integer HW_BATCH_MAX_VERTICES = 256;
    localparam integer AXI_PIXELS_PER_BEAT = 4;
    localparam integer TILE_WIDTH = 16;
    localparam integer TILE_HEIGHT = 16;
    localparam integer RASTER_LANES = 4;
    localparam [ADDR_WIDTH-1:0] CONTROL_OFFSET = 64'h00ff_0000;
    localparam [ADDR_WIDTH-1:0] CONTROL_ALIAS = 64'h0001_0000;
    localparam [31:0] DEFAULT_CLEAR = 32'hff101820;
    localparam [31:0] DEFAULT_TARGET_LO = 32'h8f000000;
    localparam [31:0] DEFAULT_TARGET_HI = 32'h00000000;
    localparam [31:0] RASTER_MAGIC = 32'h47505535; // "GPU5"
    // Guarded Q8 affine RGBA planes; setup beat 4 bit 109 selects Q8 color.
    // Existing native present and profile-specific diagnostics are retained.
    localparam [31:0] RASTER_VERSION_STABLE = 32'h000e0099;
    localparam [31:0] RASTER_VERSION_FURY = 32'h000f00a2;
    localparam [31:0] RASTER_VERSION =
        FURY_PROFILE != 0 ? RASTER_VERSION_FURY : RASTER_VERSION_STABLE;
    localparam [31:0] CMD_MAGIC = 32'h4750_4342; // "GPCB"
    localparam [31:0] CMD_ABI_VERSION = 32'h0001_0009;
    localparam [31:0] CMD_SET_FRAMEBUFFER = 32'd1;
    localparam [31:0] CMD_CLEAR_COLOR = 32'd2;
    localparam [31:0] CMD_BIND_VERTEX_BUFFER = 32'd3;
    localparam [31:0] CMD_BIND_INDEX_BUFFER = 32'd4;
    localparam [31:0] CMD_DRAW_INDEXED = 32'd5;
    localparam [31:0] CMD_FENCE = 32'd6;
    localparam [31:0] CMD_BIND_TEXTURE_TABLE = 32'd7;
    localparam [31:0] CMD_SET_PRESENT_TARGET = 32'd8;
    localparam [31:0] CMD_END = 32'd0;
    localparam [31:0] VERTEX_SCREEN_XYZI32 = 32'd1;
    localparam [31:0] VERTEX_MODEL_XYZ_Q16_16 = 32'd2;
    localparam [31:0] INDEX_TRI16_COLOR32 = 32'd4;
    localparam [31:0] INDEX_DRAW_ARRAYS_V1 = 32'd5;
    localparam [31:0] TEXTURE_DESCRIPTOR_V1 = 32'd1;
    localparam signed [31:0] DEPTH_CLEAR = 32'sh7fff_ffff;
    localparam [1:0] AXI_RESP_OKAY = 2'b00;

    localparam [5:0] RST_IDLE = 6'd0;
    localparam [5:0] RST_DONE = 6'd11;
    localparam [5:0] RST_CMD_HEADER_AR = 6'd31;
    localparam [5:0] RST_CMD_HEADER_R = 6'd32;
    localparam [5:0] RST_CMD_FETCH_AR = 6'd33;
    localparam [5:0] RST_CMD_FETCH_R = 6'd34;
    localparam [5:0] RST_CMD_FETCH2_AR = 6'd35;
    localparam [5:0] RST_CMD_FETCH2_R = 6'd36;
    localparam [5:0] RST_CMD_DRAW_DIV = 6'd37;
    localparam [5:0] RST_CMD_ADVANCE = 6'd38;
    localparam [5:0] RST_CMD_FETCH2_VALIDATE = 6'd39;
    localparam [5:0] RST_CMD_FETCH2_COMMIT = 6'd40;
    localparam [5:0] RST_CMD_FETCH2_DECIDE = 6'd41;
    localparam [5:0] RST_CMD_HEADER_COMMIT = 6'd42;
    localparam [5:0] RST_CMD_PTR_ADD_WAIT = 6'd43;
    localparam [5:0] RST_CMD_FETCH_DECIDE = 6'd44;
    localparam [5:0] RST_STREAM_START = 6'd45;
    localparam [5:0] RST_STREAM_WAIT = 6'd46;
    localparam [5:0] RST_GEOMETRY_START = 6'd47;
    localparam [5:0] RST_GEOMETRY_WAIT = 6'd48;
    localparam [5:0] RST_PRESENT_START = 6'd49;
    localparam [5:0] RST_PRESENT_WAIT = 6'd50;

    wire [31:0] hw_clear_color;
    wire [31:0] hw_triangle_count;
    wire [63:0] target_base_addr;
    wire start_pending;
    reg render_busy;
    wire render_done;
    wire render_error;
    wire [27:0] render_fault_syndrome;
    wire [31:0] done_seq;
    reg [31:0] render_cycle_counter_low;
    reg [31:0] render_cycle_counter_high;
    wire [63:0] render_cycle_counter = {
        render_cycle_counter_high, render_cycle_counter_low};
    wire [63:0] last_render_cycles;
    wire [31:0] active_triangle_count;
    wire indexed_draw_mode;
    wire command_buffer_mode;
    wire [31:0] hw_vertex_count;
    wire [63:0] command_base_addr;
    wire [31:0] command_size_bytes;
    // Only the explicitly selected low-clock debug build may contain probes.
    localparam integer CORRUPTION_DEBUG_ENABLED =
        CORRUPTION_DIAGNOSTICS != 0 && FURY_PROFILE != 0 &&
        GPU_CLOCK_HZ == 100000000 && TMU_CLOCK_HZ == 120000000;
    wire [31:0] fragment_probe_config;
    wire geometry_trace_enable;
    wire [31:0] fragment_probe_status;
    wire [511:0] fragment_probe_details;
    wire [31:0] fragment_probe_triangle;
    wire signed [31:0] fragment_probe_u_over_w;
    wire signed [31:0] fragment_probe_v_over_w;
    wire signed [31:0] fragment_probe_inv_w;
    wire signed [31:0] fragment_probe_u;
    wire signed [31:0] fragment_probe_v;
    wire [31:0] fragment_probe_texel;
    wire [31:0] fragment_probe_primary;
    wire [31:0] fragment_probe_destination;
    wire [31:0] fragment_probe_final;
    wire signed [31:0] fragment_probe_depth;
    wire [31:0] fragment_probe_texture_debug;
    wire [31:0] fragment_probe_pipeline_state;
    wire [31:0] fragment_probe_texture_index;
    wire signed [31:0] fragment_probe_u_dx;
    wire signed [31:0] fragment_probe_u_dy;
    wire signed [31:0] fragment_probe_u_c;
    wire signed [31:0] fragment_probe_v_dx;
    wire signed [31:0] fragment_probe_v_dy;
    wire signed [31:0] fragment_probe_v_c;
    wire [31:0] fragment_probe_reject_status;
    wire [31:0] fragment_probe_reject_triangle;
    wire [31:0] fragment_probe_reject_pipeline_state;
    wire signed [31:0] fragment_probe_reject_incoming_depth;
    wire signed [31:0] fragment_probe_reject_stored_depth;
    wire fragment_probe_config_write;

    reg [5:0] render_state;
    (* DONT_TOUCH = "TRUE" *) reg stream_renderer_start_q;
    reg [63:0] cmd_ptr;
    localparam [1:0] CMD_PTR_ACTION_HEADER = 2'd0;
    localparam [1:0] CMD_PTR_ACTION_FETCH2 = 2'd1;
    localparam [1:0] CMD_PTR_ACTION_ADVANCE = 2'd2;
    reg [1:0] cmd_ptr_add_action;
    reg [31:0] cmd_bytes_remaining;
    reg [127:0] cmd_beat0;
    reg [127:0] cmd_beat1;
    reg [1:0] cmd_beat1_resp;
    reg [31:0] cmd_header_size_q;
    (* DONT_TOUCH = "TRUE" *) reg cmd_header_invalid_q;
    (* DONT_TOUCH = "TRUE" *) reg cmd_fetch_invalid_q;
    reg cmd_fetch_two_beats_q;
    reg [31:0] cmd_type;
    reg [31:0] cmd_size;
    reg [63:0] cmd_vertex_addr;
    reg [63:0] cmd_primitive_addr;
    reg [31:0] cmd_vertex_count;
    reg [31:0] cmd_triangle_count;
    reg [31:0] cmd_dividend;
    reg [31:0] cmd_div_quotient;
    reg [1:0] cmd_div_remainder;
    reg [5:0] cmd_div_count;
    reg [31:0] cmd_vertex_format;
    reg [31:0] cmd_index_format;
    reg [31:0] cmd_index_count;
    reg [63:0] cmd_texture_descriptor_addr;
    reg [31:0] cmd_texture_descriptor_count;
    reg [31:0] cmd_texture_generation;
    reg cmd_texture_valid;
    reg [15:0] cmd_framebuffer_width;
    reg [15:0] cmd_framebuffer_height;
    reg [31:0] cmd_framebuffer_stride;
    reg cmd_framebuffer_valid;
    reg [63:0] cmd_present_addr;
    reg [15:0] cmd_present_width;
    reg [15:0] cmd_present_height;
    reg [31:0] cmd_present_stride;
    reg cmd_present_valid;
    // Register the completed draw packet before launching the tile renderer.
    // Command-format decode and geometry selection must not feed the renderer's
    // hot state machine combinationally at the GPU clock rate.
    reg [63:0] stream_launch_vertex_base_addr;
    reg stream_launch_vertex_extended_format;
    reg [63:0] stream_launch_primitive_base_addr;
    reg [31:0] stream_launch_vertex_count;
    reg [31:0] stream_launch_triangle_count;
    reg stream_launch_geometry_mode;
    reg [ADDR_WIDTH-1:0] cmd_m_axi_araddr;
    reg cmd_m_axi_arvalid;
    reg cmd_m_axi_rready;
    wire cmd_ptr_add_request =
        (render_state == RST_CMD_HEADER_COMMIT &&
         !cmd_header_invalid_q) ||
        (render_state == RST_CMD_FETCH2_AR &&
         !cmd_m_axi_arvalid) ||
        (render_state == RST_CMD_ADVANCE && cmd_type != CMD_END);
    wire signed [63:0] cmd_ptr_add_base =
        render_state == RST_CMD_HEADER_COMMIT ?
            $signed(command_base_addr) : $signed(cmd_ptr);
    wire signed [63:0] cmd_ptr_add_offset =
        render_state == RST_CMD_ADVANCE ?
            $signed({32'd0, cmd_size}) : 64'sd16;
    wire cmd_ptr_add_valid;
    wire signed [63:0] cmd_ptr_add_value;
    mygpu_s64_add_pipeline cmd_pointer_add (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .in_valid(cmd_ptr_add_request),
        .in_a(cmd_ptr_add_base),
        .in_b(cmd_ptr_add_offset),
        .out_valid(cmd_ptr_add_valid),
        .out_value(cmd_ptr_add_value)
    );
    wire model_geometry_mode =
        cmd_vertex_format == VERTEX_MODEL_XYZ_Q16_16 &&
        cmd_index_format == INDEX_DRAW_ARRAYS_V1;
    wire pretransformed_geometry_mode =
        cmd_vertex_format == VERTEX_SCREEN_XYZI32 &&
        cmd_index_format == INDEX_TRI16_COLOR32;
    wire [M_AXI_ID_WIDTH-1:0] stream_m_axi_arid;
    wire [ADDR_WIDTH-1:0] stream_m_axi_araddr;
    wire [7:0] stream_m_axi_arlen;
    wire [2:0] stream_m_axi_arsize;
    wire [1:0] stream_m_axi_arburst;
    wire stream_m_axi_arlock;
    wire [3:0] stream_m_axi_arcache;
    wire [2:0] stream_m_axi_arprot;
    wire [3:0] stream_m_axi_arqos;
    wire stream_m_axi_arvalid;
    wire stream_m_axi_arready;
    wire stream_m_axi_rready;
    wire [M_AXI_ID_WIDTH-1:0] stream_m_axi_awid;
    wire [ADDR_WIDTH-1:0] stream_m_axi_awaddr;
    wire [7:0] stream_m_axi_awlen;
    wire [2:0] stream_m_axi_awsize;
    wire [1:0] stream_m_axi_awburst;
    wire stream_m_axi_awlock;
    wire [3:0] stream_m_axi_awcache;
    wire [2:0] stream_m_axi_awprot;
    wire [3:0] stream_m_axi_awqos;
    wire stream_m_axi_awvalid;
    wire stream_m_axi_awready;
    wire stream_m_axi_awready_frontend;
    wire [DATA_WIDTH-1:0] stream_m_axi_wdata;
    wire [STRB_WIDTH-1:0] stream_m_axi_wstrb;
    wire stream_m_axi_wlast;
    wire stream_m_axi_wvalid;
    wire stream_m_axi_wready;
    wire [1:0] stream_m_axi_bresp;
    wire stream_m_axi_bvalid;
    wire stream_m_axi_bready;
    wire [M_AXI_ID_WIDTH-1:0] routed_m_axi_bid;
    wire [M_AXI_ID_WIDTH-1:0] selected_m_axi_arid;
    wire [ADDR_WIDTH-1:0] selected_m_axi_araddr;
    wire [7:0] selected_m_axi_arlen;
    wire [2:0] selected_m_axi_arsize;
    wire [1:0] selected_m_axi_arburst;
    wire selected_m_axi_arlock;
    wire [3:0] selected_m_axi_arcache;
    wire [2:0] selected_m_axi_arprot;
    wire [3:0] selected_m_axi_arqos;
    wire selected_m_axi_arvalid;
    wire selected_m_axi_arready;
    wire [M_AXI_ID_WIDTH-1:0] routed_m_axi_rid;
    wire [DATA_WIDTH-1:0] routed_m_axi_rdata;
    wire [1:0] routed_m_axi_rresp;
    wire routed_m_axi_rlast;
    wire routed_m_axi_rvalid;
    wire selected_m_axi_rready;
    wire stream_renderer_done;
    wire stream_renderer_error;
    wire stream_read_active;
    wire stream_write_active;
    wire geometry_active;
    reg stream_axi_active_q;
    reg geometry_axi_active_q;
    reg present_axi_active_q;
    wire geometry_done_raw;
    wire geometry_done;
    wire geometry_error;
    wire [31:0] geometry_vertex_count;
    wire [31:0] geometry_triangle_count;
    wire [31:0] geometry_debug_clip_coord_saturations;
    wire [31:0] geometry_debug_uv_saturations;
    wire [31:0] geometry_debug_clip_distance_overflows;
    wire [31:0] geometry_debug_clip_attribute_overflows;
    wire [31:0] geometry_debug_clip_intersections;
    wire [31:0] geometry_debug_clipped_primitives;
    wire [31:0] geometry_debug_total_cycles;
    wire [31:0] geometry_debug_vertex_read_cycles;
    wire [31:0] geometry_debug_transform_cycles;
    wire [31:0] geometry_debug_vertex_write_cycles;
    wire [31:0] geometry_debug_primitive_read_cycles;
    wire [31:0] geometry_debug_clip_cycles;
    wire [31:0] geometry_debug_primitive_write_cycles;
    wire [31:0] geometry_debug_axi_read_wait_cycles;
    wire [31:0] geometry_debug_axi_write_wait_cycles;
    wire [31:0] geometry_debug_vertex_cache_hits;
    wire [31:0] geometry_debug_vertex_cache_misses;
    wire [31:0] geometry_debug_axi_read_bursts;
    wire [31:0] geometry_debug_axi_write_bursts;
    wire geometry_vertex_phase_active;
    wire geometry_primitive_phase_active;
    wire geometry_stream_valid_raw;
    wire geometry_stream_input_ready;
    wire [1:0] geometry_stream_kind_raw;
    wire [255:0] geometry_stream_data_raw;
    wire geometry_stream_valid;
    wire geometry_stream_ready;
    wire [1:0] geometry_stream_kind;
    wire [255:0] geometry_stream_data;
    wire [257:0] geometry_stream_fifo_data;
    reg geometry_done_pending;
    wire present_active;
    wire present_done;
    wire present_error;
    wire [M_AXI_ID_WIDTH-1:0] present_m_axi_arid;
    wire [ADDR_WIDTH-1:0] present_m_axi_araddr;
    wire [7:0] present_m_axi_arlen;
    wire [2:0] present_m_axi_arsize;
    wire [1:0] present_m_axi_arburst;
    wire present_m_axi_arlock;
    wire [3:0] present_m_axi_arcache;
    wire [2:0] present_m_axi_arprot;
    wire [3:0] present_m_axi_arqos;
    wire present_m_axi_arvalid;
    wire present_m_axi_arready;
    wire present_m_axi_rready;
    wire [M_AXI_ID_WIDTH-1:0] present_m_axi_awid;
    wire [ADDR_WIDTH-1:0] present_m_axi_awaddr;
    wire [7:0] present_m_axi_awlen;
    wire [2:0] present_m_axi_awsize;
    wire [1:0] present_m_axi_awburst;
    wire present_m_axi_awlock;
    wire [3:0] present_m_axi_awcache;
    wire [2:0] present_m_axi_awprot;
    wire [3:0] present_m_axi_awqos;
    wire present_m_axi_awvalid;
    wire present_m_axi_awready;
    wire [DATA_WIDTH-1:0] present_m_axi_wdata;
    wire [STRB_WIDTH-1:0] present_m_axi_wstrb;
    wire present_m_axi_wlast;
    wire present_m_axi_wvalid;
    wire present_m_axi_wready;
    wire present_m_axi_bready;
    wire [M_AXI_ID_WIDTH-1:0] geometry_m_axi_arid;
    wire [ADDR_WIDTH-1:0] geometry_m_axi_araddr;
    wire [7:0] geometry_m_axi_arlen;
    wire [2:0] geometry_m_axi_arsize;
    wire [1:0] geometry_m_axi_arburst;
    wire geometry_m_axi_arlock;
    wire [3:0] geometry_m_axi_arcache;
    wire [2:0] geometry_m_axi_arprot;
    wire [3:0] geometry_m_axi_arqos;
    wire geometry_m_axi_arvalid;
    wire geometry_m_axi_arready;
    wire geometry_m_axi_rready;
    wire geometry_m_axi_rvalid_routed;
    wire stream_m_axi_rvalid_routed;
    localparam [M_AXI_ID_WIDTH-1:0] GEOMETRY_READ_ID =
        {M_AXI_ID_WIDTH{1'b1}};
    wire geometry_ar_selected = geometry_active && geometry_m_axi_arvalid;
    // Geometry owns a dedicated AXI ID. Decode the response from the ID alone
    // so stream/present ownership is not part of the geometry-valid path.
    wire geometry_read_response = routed_m_axi_rvalid &&
        routed_m_axi_rid == GEOMETRY_READ_ID;
    wire [M_AXI_ID_WIDTH-1:0] selected_m_axi_awid;
    wire [ADDR_WIDTH-1:0] selected_m_axi_awaddr;
    wire [7:0] selected_m_axi_awlen;
    wire [2:0] selected_m_axi_awsize;
    wire [1:0] selected_m_axi_awburst;
    wire selected_m_axi_awlock;
    wire [3:0] selected_m_axi_awcache;
    wire [2:0] selected_m_axi_awprot;
    wire [3:0] selected_m_axi_awqos;
    wire selected_m_axi_awvalid;
    wire selected_m_axi_awready;
    wire [DATA_WIDTH-1:0] selected_m_axi_wdata;
    wire [STRB_WIDTH-1:0] selected_m_axi_wstrb;
    wire selected_m_axi_wlast;
    wire selected_m_axi_wvalid;
    wire selected_m_axi_wready;
    wire [1:0] selected_m_axi_bresp;
    wire selected_m_axi_bvalid;
    wire selected_m_axi_bready;

    localparam integer AXI_ADDR_PAYLOAD_WIDTH =
        M_AXI_ID_WIDTH + ADDR_WIDTH + 25;
    localparam integer AXI_WRITE_PAYLOAD_WIDTH =
        DATA_WIDTH + STRB_WIDTH + 1;
    localparam integer AXI_READ_PAYLOAD_WIDTH =
        M_AXI_ID_WIDTH + DATA_WIDTH + 3;
    localparam integer AXI_WRITE_RESPONSE_WIDTH =
        M_AXI_ID_WIDTH + 2;
    wire [AXI_ADDR_PAYLOAD_WIDTH-1:0] m_axi_aw_slice_data;
    wire [AXI_ADDR_PAYLOAD_WIDTH-1:0] stream_m_axi_aw_slice_data;
    wire stream_m_axi_aw_slice_valid;
    wire stream_m_axi_aw_slice_ready;
    wire [M_AXI_ID_WIDTH-1:0] stream_buffered_m_axi_awid;
    wire [ADDR_WIDTH-1:0] stream_buffered_m_axi_awaddr;
    wire [7:0] stream_buffered_m_axi_awlen;
    wire [2:0] stream_buffered_m_axi_awsize;
    wire [1:0] stream_buffered_m_axi_awburst;
    wire stream_buffered_m_axi_awlock;
    wire [3:0] stream_buffered_m_axi_awcache;
    wire [2:0] stream_buffered_m_axi_awprot;
    wire [3:0] stream_buffered_m_axi_awqos;
    wire [AXI_WRITE_PAYLOAD_WIDTH-1:0] m_axi_w_slice_data;
    wire [AXI_WRITE_PAYLOAD_WIDTH-1:0] stream_m_axi_w_slice_data;
    wire stream_m_axi_w_slice_valid;
    wire stream_m_axi_w_slice_ready;
    wire [DATA_WIDTH-1:0] stream_buffered_m_axi_wdata;
    wire [STRB_WIDTH-1:0] stream_buffered_m_axi_wstrb;
    wire stream_buffered_m_axi_wlast;
    wire [AXI_WRITE_RESPONSE_WIDTH-1:0] m_axi_b_slice_data;
    wire [AXI_ADDR_PAYLOAD_WIDTH-1:0] m_axi_ar_slice_data;
    wire [AXI_ADDR_PAYLOAD_WIDTH-1:0] stream_m_axi_ar_slice_data;
    wire stream_m_axi_ar_slice_valid;
    wire stream_m_axi_ar_slice_ready;
    wire [M_AXI_ID_WIDTH-1:0] stream_buffered_m_axi_arid;
    wire [ADDR_WIDTH-1:0] stream_buffered_m_axi_araddr;
    wire [7:0] stream_buffered_m_axi_arlen;
    wire [2:0] stream_buffered_m_axi_arsize;
    wire [1:0] stream_buffered_m_axi_arburst;
    wire stream_buffered_m_axi_arlock;
    wire [3:0] stream_buffered_m_axi_arcache;
    wire [2:0] stream_buffered_m_axi_arprot;
    wire [3:0] stream_buffered_m_axi_arqos;
    wire [AXI_READ_PAYLOAD_WIDTH-1:0] m_axi_r_slice_data;
    wire m_axi_r_slice_valid;
    wire m_axi_r_slice_ready;
    wire [AXI_READ_PAYLOAD_WIDTH-1:0] geometry_m_axi_r_slice_data;
    wire geometry_m_axi_r_slice_input_ready;
    wire [M_AXI_ID_WIDTH-1:0] geometry_buffered_m_axi_rid;
    wire [DATA_WIDTH-1:0] geometry_buffered_m_axi_rdata;
    wire [1:0] geometry_buffered_m_axi_rresp;
    wire geometry_buffered_m_axi_rlast;

    wire [31:0] debug_lane0_jobs;
    wire [31:0] debug_lane1_jobs;
    wire [31:0] debug_lane2_jobs;
    wire [31:0] debug_lane3_jobs;
    wire [31:0] debug_lane0_done;
    wire [31:0] debug_lane1_done;
    wire [31:0] debug_lane2_done;
    wire [31:0] debug_lane3_done;
    wire [31:0] debug_scheduler_max_outstanding;
    wire [31:0] debug_arb_lane0_grants;
    wire [31:0] debug_arb_lane1_grants;
    wire [31:0] debug_arb_lane2_grants;
    wire [31:0] debug_arb_lane3_grants;
    wire [31:0] debug_rd_arb_lane0_grants;
    wire [31:0] debug_rd_arb_lane1_grants;
    wire [31:0] debug_rd_arb_lane2_grants;
    wire [31:0] debug_rd_arb_lane3_grants;
    wire [31:0] debug_wr_arb_lane0_grants;
    wire [31:0] debug_wr_arb_lane1_grants;
    wire [31:0] debug_wr_arb_lane2_grants;
    wire [31:0] debug_wr_arb_lane3_grants;
    wire [31:0] debug_tile_list_overflows;
    wire [31:0] debug_lane0_busy_cycles;
    wire [31:0] debug_lane1_busy_cycles;
    wire [31:0] debug_lane2_busy_cycles;
    wire [31:0] debug_lane3_busy_cycles;
    wire [31:0] debug_lane0_wait_tile_cycles;
    wire [31:0] debug_lane1_wait_tile_cycles;
    wire [31:0] debug_lane2_wait_tile_cycles;
    wire [31:0] debug_lane3_wait_tile_cycles;
    wire [31:0] debug_lane0_wait_writeback_cycles;
    wire [31:0] debug_lane1_wait_writeback_cycles;
    wire [31:0] debug_lane2_wait_writeback_cycles;
    wire [31:0] debug_lane3_wait_writeback_cycles;
    wire [31:0] debug_lane0_raster_cycles;
    wire [31:0] debug_lane1_raster_cycles;
    wire [31:0] debug_lane2_raster_cycles;
    wire [31:0] debug_lane3_raster_cycles;
    wire [31:0] debug_lane0_writer_cycles;
    wire [31:0] debug_lane1_writer_cycles;
    wire [31:0] debug_lane2_writer_cycles;
    wire [31:0] debug_lane3_writer_cycles;
    wire [31:0] debug_lane0_aw_stall_cycles;
    wire [31:0] debug_lane1_aw_stall_cycles;
    wire [31:0] debug_lane2_aw_stall_cycles;
    wire [31:0] debug_lane3_aw_stall_cycles;
    wire [31:0] debug_lane0_w_stall_cycles;
    wire [31:0] debug_lane1_w_stall_cycles;
    wire [31:0] debug_lane2_w_stall_cycles;
    wire [31:0] debug_lane3_w_stall_cycles;
    wire [31:0] debug_arb_wait_cycles;
    wire [31:0] debug_tiles_processed;
    wire [31:0] debug_empty_tiles;
    wire [31:0] debug_nonempty_tiles;
    reg [31:0] debug_phase_command_fetch_cycles;
    reg [31:0] debug_phase_vertex_fetch_cycles;
    reg [31:0] debug_phase_primitive_fetch_cycles;
    reg [1:0] debug_phase_renderer_mode;
    wire [31:0] stream_debug_phase_input_fetch_cycles;
    wire [31:0] stream_debug_phase_setup_cycles;
    wire [31:0] stream_debug_phase_bin_cycles;
    wire [31:0] stream_debug_phase_clear_cycles;
    wire [31:0] stream_debug_phase_tile_fetch_cycles;
    wire [31:0] stream_debug_phase_raster_cycles;
    wire [31:0] stream_debug_phase_write_cycles;
    wire [31:0] stream_debug_phase_axi_read_stall_cycles;
    wire [31:0] stream_debug_phase_axi_write_stall_cycles;
    wire [31:0] stream_debug_varying_saturations;
    wire [31:0] stream_debug_error_code;
    wire [31:0] stream_debug_error_state;
    wire [31:0] stream_debug_error_tri_index;
    wire [31:0] stream_debug_error_tile_index;
    wire [31:0] stream_debug_error_iter_tile_index;
    wire [31:0] stream_debug_error_list_pos;
    wire [31:0] stream_debug_error_tile_list_end;
    wire [31:0] stream_debug_error_tile_count;
    wire [31:0] stream_debug_error_tile_offset;
    wire [31:0] stream_debug_error_tile_cursor;
    wire [31:0] stream_debug_error_prefix_sum;
    wire [31:0] stream_debug_error_axi_resp;
    wire [31:0] stream_debug_error_list_word;
    wire [31:0] stream_debug_error_list_read_addr;
    wire [31:0] stream_debug_error_setup_read_addr;
    wire [31:0] stream_debug_error_triangle_count;
    wire [31:0] stream_debug_tile_list_write_count;
    wire [31:0] stream_debug_error_tile_list_write_count;
    wire [31:0] stream_debug_last_tile_list_write_addr;
    wire [31:0] stream_debug_last_tile_list_write_word;
    wire [31:0] stream_debug_small_tile_count;
    wire [31:0] stream_debug_small_tile_entries;
    wire [31:0] stream_debug_ddr_tile_flush_count;
    wire [31:0] stream_debug_ddr_tile_fetch_count;
    wire [31:0] stream_debug_tile_hist_le4;
    wire [31:0] stream_debug_tile_hist_5_8;
    wire [31:0] stream_debug_tile_hist_9_16;
    wire [31:0] stream_debug_tile_hist_17_32;
    wire [31:0] stream_debug_tile_hist_gt32;
    wire [31:0] stream_debug_nonempty_tile_count;
    wire [31:0] stream_debug_tile_entry_total;
    wire [31:0] stream_debug_page_write_count;
    wire [31:0] stream_debug_page_alloc_count;
    wire [31:0] stream_debug_page_full_count;
    wire [31:0] stream_debug_page_partial_count;
    wire [31:0] stream_debug_lane0_tiles_dispatched;
    wire [31:0] stream_debug_lane1_tiles_dispatched;
    wire [31:0] stream_debug_lane2_tiles_dispatched;
    wire [31:0] stream_debug_lane3_tiles_dispatched;
    wire [31:0] stream_debug_lane0_tiles_done;
    wire [31:0] stream_debug_lane1_tiles_done;
    wire [31:0] stream_debug_lane2_tiles_done;
    wire [31:0] stream_debug_lane3_tiles_done;
    wire [31:0] stream_debug_lane0_busy_cycles;
    wire [31:0] stream_debug_lane1_busy_cycles;
    wire [31:0] stream_debug_lane2_busy_cycles;
    wire [31:0] stream_debug_lane3_busy_cycles;
    wire [31:0] stream_debug_lane0_wait_tile_fetch_cycles;
    wire [31:0] stream_debug_lane1_wait_tile_fetch_cycles;
    wire [31:0] stream_debug_lane2_wait_tile_fetch_cycles;
    wire [31:0] stream_debug_lane3_wait_tile_fetch_cycles;
    wire [31:0] stream_debug_lane0_wait_writeback_cycles;
    wire [31:0] stream_debug_lane1_wait_writeback_cycles;
    wire [31:0] stream_debug_lane2_wait_writeback_cycles;
    wire [31:0] stream_debug_lane3_wait_writeback_cycles;
    wire [31:0] stream_debug_lane0_raster_cycles;
    wire [31:0] stream_debug_lane1_raster_cycles;
    wire [31:0] stream_debug_lane2_raster_cycles;
    wire [31:0] stream_debug_lane3_raster_cycles;
    wire [31:0] stream_debug_lane0_writer_cycles;
    wire [31:0] stream_debug_lane1_writer_cycles;
    wire [31:0] stream_debug_lane2_writer_cycles;
    wire [31:0] stream_debug_lane3_writer_cycles;
    wire [31:0] stream_debug_lane0_aw_stall_cycles;
    wire [31:0] stream_debug_lane1_aw_stall_cycles;
    wire [31:0] stream_debug_lane2_aw_stall_cycles;
    wire [31:0] stream_debug_lane3_aw_stall_cycles;
    wire [31:0] stream_debug_lane0_w_stall_cycles;
    wire [31:0] stream_debug_lane1_w_stall_cycles;
    wire [31:0] stream_debug_lane2_w_stall_cycles;
    wire [31:0] stream_debug_lane3_w_stall_cycles;
    wire [31:0] stream_debug_rd_arb_lane0_grants;
    wire [31:0] stream_debug_rd_arb_lane1_grants;
    wire [31:0] stream_debug_rd_arb_lane2_grants;
    wire [31:0] stream_debug_rd_arb_lane3_grants;
    wire [31:0] stream_debug_wr_arb_lane0_grants;
    wire [31:0] stream_debug_wr_arb_lane1_grants;
    wire [31:0] stream_debug_wr_arb_lane2_grants;
    wire [31:0] stream_debug_wr_arb_lane3_grants;
    wire [31:0] stream_debug_arb_wait_cycles;
    wire [31:0] stream_debug_scheduler_max_outstanding;
    wire [31:0] stream_debug_tiles_processed;
    wire [31:0] stream_debug_empty_tiles;
    wire [31:0] stream_debug_nonempty_tiles;
    wire [31:0] stream_debug_lane0_skipped_write_tiles;
    wire [31:0] stream_debug_lane1_skipped_write_tiles;
    wire [31:0] stream_debug_lane2_skipped_write_tiles;
    wire [31:0] stream_debug_lane3_skipped_write_tiles;
    wire [31:0] stream_debug_fb_clear_bursts;
    wire [31:0] stream_debug_fb_clear_beats;
    wire [31:0] stream_debug_frontend_prefetch_requests;
    wire [31:0] stream_debug_frontend_prefetch_hits;
    wire [31:0] stream_debug_frontend_prefetch_misses;
    wire [31:0] stream_debug_frontend_prefetch_completions;
    wire [31:0] stream_debug_frontend_prefetch_busy_cycles;
    wire [31:0] stream_debug_frontend_prefetch_wait_cycles;
    wire [31:0] stream_debug_frontend_prefetch_ar_stall_cycles;
    wire [31:0] stream_debug_frontend_prefetch_r_stall_cycles;
    wire [31:0] stream_debug_frontend_vertex_cache_hits;
    wire [31:0] stream_debug_frontend_vertex_cache_misses;
    wire [31:0] stream_debug_tile_prefetch_current_hits;
    wire [31:0] stream_debug_tile_prefetch_next_hits;
    wire [31:0] stream_debug_tile_prefetch_requests;
    wire [31:0] stream_debug_tile_prefetch_completions;
    wire [31:0] stream_debug_tile_prefetch_wait_cycles;
    wire [31:0] stream_debug_texture_cache_hits;
    wire [31:0] stream_debug_texture_cache_misses;
    wire [31:0] stream_debug_texture_cache_fills;
    wire [31:0] stream_debug_texture_cache_flushes;
    wire [31:0] stream_debug_texture_mshr_allocations;
    wire [31:0] stream_debug_texture_mshr_coalesces;
    wire [31:0] stream_debug_texture_hit_under_miss_cycles;
    wire [31:0] stream_debug_texture_mshr_max_occupancy;
    wire [31:0] stream_debug_texture_l2_hits;
    wire [31:0] stream_debug_texture_l2_misses;
    wire [31:0] stream_debug_texture_l2_fills;
    wire [31:0] stream_debug_texture_l2_flushes;
    wire [31:0] stream_debug_texture_l2_mem_reads;
    wire [31:0] stream_debug_texture_l2_bank_stalls;
    wire [31:0] stream_debug_texture_l2_max_outstanding;
    wire [31:0] stream_debug_texture_l2_parallel_cycles;
    wire [31:0] stream_debug_texture_context_sum_cycles;
    wire [31:0] stream_debug_texture_context_active_cycles;
    wire [31:0] stream_debug_texture_context_parallel_cycles;
    wire [31:0] stream_debug_texture_context_full_cycles;
    wire [31:0] stream_debug_texture_context_max_inflight;
    wire [31:0] stream_debug_setup_cache_hits;
    wire [31:0] stream_debug_setup_cache_misses;
    wire [31:0] stream_debug_setup_cache_fills;
    wire [31:0] stream_debug_setup_cache_coalesced;
    wire [31:0] stream_debug_perspective_requests;
    wire [31:0] stream_debug_perspective_req_stall_cycles;
    wire [31:0] stream_debug_perspective_rsp_wait_cycles;
    wire [31:0] stream_debug_texture_requests;
    wire [31:0] stream_debug_texture_req_stall_cycles;
    wire [31:0] stream_debug_texture_rsp_wait_cycles;
    wire [31:0] stream_debug_setup_req_stall_cycles;
    wire [31:0] stream_debug_setup_rsp_wait_cycles;
    wire [31:0] debug_phase_input_fetch_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_phase_input_fetch_cycles : 32'd0;
    wire [31:0] debug_phase_setup_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_phase_setup_cycles : 32'd0;
    wire [31:0] debug_phase_bin_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_phase_bin_cycles : 32'd0;
    wire [31:0] debug_phase_clear_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_phase_clear_cycles : 32'd0;
    wire [31:0] debug_phase_tile_fetch_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_phase_tile_fetch_cycles : 32'd0;
    wire [31:0] debug_phase_raster_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_phase_raster_cycles : 32'd0;
    wire [31:0] debug_phase_write_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_phase_write_cycles : 32'd0;
    wire [31:0] debug_phase_axi_read_stall_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_phase_axi_read_stall_cycles : 32'd0;
    wire [31:0] debug_phase_axi_write_stall_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_phase_axi_write_stall_cycles : 32'd0;

    // Command fetch owns AXI only outside geometry/present/stream states.
    // Use its local registered ready instead of the shared response-ready mux;
    // otherwise renderer backpressure becomes a false combinational input to
    // every command-parser register enable.
    wire cmd_m_axi_ar_hs = cmd_m_axi_arvalid && selected_m_axi_arready;
    wire cmd_m_axi_r_hs = routed_m_axi_rvalid && cmd_m_axi_rready;
    assign selected_m_axi_arid = geometry_ar_selected ? geometry_m_axi_arid :
        (present_active ? present_m_axi_arid :
         (stream_read_active ? stream_buffered_m_axi_arid :
          {M_AXI_ID_WIDTH{1'b0}}));
    assign selected_m_axi_arlen = geometry_ar_selected ? geometry_m_axi_arlen :
        (present_active ? present_m_axi_arlen :
         (stream_read_active ? stream_buffered_m_axi_arlen : 8'd0));
    assign selected_m_axi_arsize = geometry_ar_selected ? geometry_m_axi_arsize :
        (present_active ? present_m_axi_arsize :
         (stream_read_active ? stream_buffered_m_axi_arsize : 3'd4));
    assign selected_m_axi_arburst = geometry_ar_selected ?
        geometry_m_axi_arburst :
        (present_active ? present_m_axi_arburst :
         (stream_read_active ? stream_buffered_m_axi_arburst : 2'b01));
    assign selected_m_axi_arlock = geometry_ar_selected ?
        geometry_m_axi_arlock :
        (present_active ? present_m_axi_arlock :
         (stream_read_active ? stream_buffered_m_axi_arlock : 1'b0));
    assign selected_m_axi_arcache = geometry_ar_selected ?
        geometry_m_axi_arcache :
        (present_active ? present_m_axi_arcache :
         (stream_read_active ? stream_buffered_m_axi_arcache : 4'b0011));
    assign selected_m_axi_arprot = geometry_ar_selected ?
        geometry_m_axi_arprot :
        (present_active ? present_m_axi_arprot :
         (stream_read_active ? stream_buffered_m_axi_arprot : 3'b000));
    assign selected_m_axi_arqos = geometry_ar_selected ? geometry_m_axi_arqos :
        (present_active ? present_m_axi_arqos :
         (stream_read_active ? stream_buffered_m_axi_arqos : 4'b0000));

    mygpu_geometry_frontend #(
        .VARYING_EXTRA_PRECISION(FURY_PROFILE),
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .M_AXI_ID_WIDTH(M_AXI_ID_WIDTH)
    ) geometry_frontend (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .start(render_state == RST_GEOMETRY_START),
        .source_vertex_base(cmd_vertex_addr),
        .source_vertex_count(cmd_vertex_count),
        .source_draw_base(cmd_primitive_addr),
        .source_draw_count(cmd_index_count),
        .expected_triangle_count(cmd_triangle_count),
        .busy(),
        .done(geometry_done_raw),
        .error(geometry_error),
        .output_vertex_count(geometry_vertex_count),
        .output_triangle_count(geometry_triangle_count),
        .debug_clip_coord_saturations(
            geometry_debug_clip_coord_saturations),
        .debug_uv_saturations(geometry_debug_uv_saturations),
        .debug_clip_distance_overflows(
            geometry_debug_clip_distance_overflows),
        .debug_clip_attribute_overflows(
            geometry_debug_clip_attribute_overflows),
        .debug_clip_intersections(geometry_debug_clip_intersections),
        .debug_clipped_primitives(geometry_debug_clipped_primitives),
        .debug_total_cycles(geometry_debug_total_cycles),
        .debug_vertex_read_cycles(geometry_debug_vertex_read_cycles),
        .debug_transform_cycles(geometry_debug_transform_cycles),
        .debug_vertex_write_cycles(geometry_debug_vertex_write_cycles),
        .debug_primitive_read_cycles(
            geometry_debug_primitive_read_cycles),
        .debug_clip_cycles(geometry_debug_clip_cycles),
        .debug_primitive_write_cycles(
            geometry_debug_primitive_write_cycles),
        .debug_axi_read_wait_cycles(
            geometry_debug_axi_read_wait_cycles),
        .debug_axi_write_wait_cycles(
            geometry_debug_axi_write_wait_cycles),
        .debug_vertex_cache_hits(geometry_debug_vertex_cache_hits),
        .debug_vertex_cache_misses(geometry_debug_vertex_cache_misses),
        .debug_axi_read_bursts(geometry_debug_axi_read_bursts),
        .debug_axi_write_bursts(geometry_debug_axi_write_bursts),
        .vertex_phase_active(geometry_vertex_phase_active),
        .primitive_phase_active(geometry_primitive_phase_active),
        .stream_valid(geometry_stream_valid_raw),
        .stream_ready(geometry_stream_input_ready),
        .stream_kind(geometry_stream_kind_raw),
        .stream_data(geometry_stream_data_raw),
        .m_axi_arid(geometry_m_axi_arid),
        .m_axi_araddr(geometry_m_axi_araddr),
        .m_axi_arlen(geometry_m_axi_arlen),
        .m_axi_arsize(geometry_m_axi_arsize),
        .m_axi_arburst(geometry_m_axi_arburst),
        .m_axi_arlock(geometry_m_axi_arlock),
        .m_axi_arcache(geometry_m_axi_arcache),
        .m_axi_arprot(geometry_m_axi_arprot),
        .m_axi_arqos(geometry_m_axi_arqos),
        .m_axi_arvalid(geometry_m_axi_arvalid),
        .m_axi_arready(geometry_m_axi_arready),
        .m_axi_rid(geometry_buffered_m_axi_rid),
        .m_axi_rdata(geometry_buffered_m_axi_rdata),
        .m_axi_rresp(geometry_buffered_m_axi_rresp),
        .m_axi_rlast(geometry_buffered_m_axi_rlast),
        .m_axi_rvalid(geometry_m_axi_rvalid_routed),
        .m_axi_rready(geometry_m_axi_rready)
    );

    // Decouple the geometry producer from the tile-renderer state machine.
    // The frontend can emit the next token into this queue while descriptor
    // lookup or setup temporarily stalls the consumer; renderer READY no
    // longer drives the CEs of the frontend's 258-bit output registers.
    mygpu_elastic_fifo2 #(
        .WIDTH(258),
        .PAYLOAD_CONTROL_REPLICAS(4)
    ) geometry_stream_stage (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local &&
                render_state != RST_GEOMETRY_START),
        .s_data({geometry_stream_kind_raw,
                 geometry_stream_data_raw}),
        .s_valid(geometry_stream_valid_raw),
        .s_ready(geometry_stream_input_ready),
        .s_ready_replica(),
        .m_data(geometry_stream_fifo_data),
        .m_valid(geometry_stream_valid),
        .m_ready(geometry_stream_ready)
    );

    assign geometry_stream_kind = geometry_stream_fifo_data[257:256];
    assign geometry_stream_data = geometry_stream_fifo_data[255:0];
    assign geometry_done = geometry_done_pending && !geometry_stream_valid;

    // The frontend's DONE is a pulse. Hold it until every accepted stream
    // token has left the elastic stage, then present one terminal cycle to
    // the renderer in ST_STREAM_HEADER.
    always @(posedge gpu_clk) begin
        if (!gpu_resetn_local || render_state == RST_GEOMETRY_START) begin
            geometry_done_pending <= 1'b0;
        end else if (geometry_done_raw) begin
            geometry_done_pending <= 1'b1;
        end else if (geometry_done_pending && !geometry_stream_valid) begin
            geometry_done_pending <= 1'b0;
        end
    end

    mygpu_vram_present_blit #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .M_AXI_ID_WIDTH(M_AXI_ID_WIDTH),
        .MAX_SOURCE_WIDTH(FB_WIDTH),
        .MAX_SOURCE_HEIGHT(FB_ACTIVE_HEIGHT),
        .MAX_DESTINATION_WIDTH(PRESENT_WIDTH),
        .MAX_DESTINATION_HEIGHT(PRESENT_HEIGHT),
        .BURST_BEATS(32),
        .SCALE_FACTOR(1)
    ) vram_present_blit (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .start(render_state == RST_PRESENT_START),
        .source_base_addr(target_base_addr),
        .source_width(cmd_present_width),
        .source_height(cmd_present_height),
        .source_stride_bytes(cmd_framebuffer_stride),
        .destination_base_addr(cmd_present_addr),
        .destination_width(cmd_present_width),
        .destination_height(cmd_present_height),
        .destination_stride_bytes(cmd_present_stride),
        .busy(),
        .done(present_done),
        .error(present_error),
        .m_axi_arid(present_m_axi_arid),
        .m_axi_araddr(present_m_axi_araddr),
        .m_axi_arlen(present_m_axi_arlen),
        .m_axi_arsize(present_m_axi_arsize),
        .m_axi_arburst(present_m_axi_arburst),
        .m_axi_arlock(present_m_axi_arlock),
        .m_axi_arcache(present_m_axi_arcache),
        .m_axi_arprot(present_m_axi_arprot),
        .m_axi_arqos(present_m_axi_arqos),
        .m_axi_arvalid(present_m_axi_arvalid),
        .m_axi_arready(present_m_axi_arready),
        .m_axi_rid(routed_m_axi_rid),
        .m_axi_rdata(routed_m_axi_rdata),
        .m_axi_rresp(routed_m_axi_rresp),
        .m_axi_rlast(routed_m_axi_rlast),
        .m_axi_rvalid(routed_m_axi_rvalid),
        .m_axi_rready(present_m_axi_rready),
        .m_axi_awid(present_m_axi_awid),
        .m_axi_awaddr(present_m_axi_awaddr),
        .m_axi_awlen(present_m_axi_awlen),
        .m_axi_awsize(present_m_axi_awsize),
        .m_axi_awburst(present_m_axi_awburst),
        .m_axi_awlock(present_m_axi_awlock),
        .m_axi_awcache(present_m_axi_awcache),
        .m_axi_awprot(present_m_axi_awprot),
        .m_axi_awqos(present_m_axi_awqos),
        .m_axi_awvalid(present_m_axi_awvalid),
        .m_axi_awready(present_m_axi_awready),
        .m_axi_wdata(present_m_axi_wdata),
        .m_axi_wstrb(present_m_axi_wstrb),
        .m_axi_wlast(present_m_axi_wlast),
        .m_axi_wvalid(present_m_axi_wvalid),
        .m_axi_wready(present_m_axi_wready),
        .m_axi_bresp(selected_m_axi_bresp),
        .m_axi_bvalid(selected_m_axi_bvalid),
        .m_axi_bready(present_m_axi_bready)
    );

    mygpu_streaming_tile_renderer #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .M_AXI_ID_WIDTH(M_AXI_ID_WIDTH),
        .TILE_WIDTH(TILE_WIDTH),
        .TILE_HEIGHT(TILE_HEIGHT),
        .AXI_PIXELS_PER_BEAT(AXI_PIXELS_PER_BEAT),
        .FB_WIDTH(FB_WIDTH),
        .FB_HEIGHT(FB_HEIGHT),
        .FB_STRIDE_BYTES(FB_STRIDE_BYTES),
        .STRB_WIDTH(STRB_WIDTH),
        .RASTER_LANES(RASTER_LANES),
        .FURY_TMU_PROFILE(FURY_PROFILE),
        .FURY_GEOMETRY_ONLY(FURY_PROFILE),
        .CORRUPTION_DIAGNOSTICS(CORRUPTION_DEBUG_ENABLED),
        .DEPTH_CLEAR(DEPTH_CLEAR)
    ) streaming_renderer (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .tmu_clk(tmu_clk),
        .tmu_resetn(tmu_resetn),
        .start(stream_renderer_start_q),
        .clear_color(hw_clear_color),
        .target_base_addr(target_base_addr),
        .framebuffer_width(cmd_framebuffer_width),
        .framebuffer_height(cmd_framebuffer_height),
        .framebuffer_stride_bytes(cmd_framebuffer_stride),
        .vertex_base_addr(stream_launch_vertex_base_addr),
        .vertex_extended_format(stream_launch_vertex_extended_format),
        .primitive_base_addr(stream_launch_primitive_base_addr),
        .vertex_count(stream_launch_vertex_count),
        .triangle_count(stream_launch_triangle_count),
        .texture_enable(cmd_texture_valid),
        .texture_descriptor_base_addr(cmd_texture_descriptor_addr),
        .texture_descriptor_count(cmd_texture_descriptor_count),
        .texture_generation(cmd_texture_generation),
        .fragment_probe_enable(fragment_probe_config[31]),
        .fragment_probe_clear(fragment_probe_config_write),
        .fragment_probe_x(fragment_probe_config[10:0]),
        .fragment_probe_y(fragment_probe_config[25:16]),
        .geometry_stream_enable(stream_launch_geometry_mode),
        .geometry_stream_valid(geometry_stream_valid),
        .geometry_stream_ready(geometry_stream_ready),
        .geometry_stream_kind(geometry_stream_kind),
        .geometry_stream_data(geometry_stream_data),
        .geometry_stream_done(geometry_done),
        .geometry_stream_error(geometry_error),
        .geometry_trace_enable(geometry_trace_enable),
        .busy(),
        .done(stream_renderer_done),
        .error(stream_renderer_error),
        .fragment_probe_status(fragment_probe_status),
        .fragment_probe_details(fragment_probe_details),
        .fragment_probe_triangle(fragment_probe_triangle),
        .fragment_probe_u_over_w(fragment_probe_u_over_w),
        .fragment_probe_v_over_w(fragment_probe_v_over_w),
        .fragment_probe_inv_w(fragment_probe_inv_w),
        .fragment_probe_u(fragment_probe_u),
        .fragment_probe_v(fragment_probe_v),
        .fragment_probe_texel(fragment_probe_texel),
        .fragment_probe_primary(fragment_probe_primary),
        .fragment_probe_destination(fragment_probe_destination),
        .fragment_probe_final(fragment_probe_final),
        .fragment_probe_depth(fragment_probe_depth),
        .fragment_probe_texture_debug(fragment_probe_texture_debug),
        .fragment_probe_pipeline_state(fragment_probe_pipeline_state),
        .fragment_probe_texture_index(fragment_probe_texture_index),
        .fragment_probe_u_dx(fragment_probe_u_dx),
        .fragment_probe_u_dy(fragment_probe_u_dy),
        .fragment_probe_u_c(fragment_probe_u_c),
        .fragment_probe_v_dx(fragment_probe_v_dx),
        .fragment_probe_v_dy(fragment_probe_v_dy),
        .fragment_probe_v_c(fragment_probe_v_c),
        .fragment_probe_reject_status(fragment_probe_reject_status),
        .fragment_probe_reject_triangle(fragment_probe_reject_triangle),
        .fragment_probe_reject_pipeline_state(
            fragment_probe_reject_pipeline_state),
        .fragment_probe_reject_incoming_depth(
            fragment_probe_reject_incoming_depth),
        .fragment_probe_reject_stored_depth(
            fragment_probe_reject_stored_depth),
        .m_axi_arid(stream_m_axi_arid),
        .m_axi_araddr(stream_m_axi_araddr),
        .m_axi_arlen(stream_m_axi_arlen),
        .m_axi_arsize(stream_m_axi_arsize),
        .m_axi_arburst(stream_m_axi_arburst),
        .m_axi_arlock(stream_m_axi_arlock),
        .m_axi_arcache(stream_m_axi_arcache),
        .m_axi_arprot(stream_m_axi_arprot),
        .m_axi_arqos(stream_m_axi_arqos),
        .m_axi_arvalid(stream_m_axi_arvalid),
        .m_axi_arready(stream_m_axi_arready),
        .m_axi_rid(routed_m_axi_rid),
        .m_axi_rdata(routed_m_axi_rdata),
        .m_axi_rresp(routed_m_axi_rresp),
        .m_axi_rlast(routed_m_axi_rlast),
        .m_axi_rvalid(stream_m_axi_rvalid_routed),
        .m_axi_rready(stream_m_axi_rready),
        .m_axi_awid(stream_m_axi_awid),
        .m_axi_awaddr(stream_m_axi_awaddr),
        .m_axi_awlen(stream_m_axi_awlen),
        .m_axi_awsize(stream_m_axi_awsize),
        .m_axi_awburst(stream_m_axi_awburst),
        .m_axi_awlock(stream_m_axi_awlock),
        .m_axi_awcache(stream_m_axi_awcache),
        .m_axi_awprot(stream_m_axi_awprot),
        .m_axi_awqos(stream_m_axi_awqos),
        .m_axi_awvalid(stream_m_axi_awvalid),
        .m_axi_awready(stream_m_axi_awready),
        .frontend_m_axi_awready(stream_m_axi_awready_frontend),
        .m_axi_wdata(stream_m_axi_wdata),
        .m_axi_wstrb(stream_m_axi_wstrb),
        .m_axi_wlast(stream_m_axi_wlast),
        .m_axi_wvalid(stream_m_axi_wvalid),
        .m_axi_wready(stream_m_axi_wready),
        .m_axi_bresp(stream_m_axi_bresp),
        .m_axi_bvalid(stream_m_axi_bvalid),
        .m_axi_bready(stream_m_axi_bready),
        .debug_phase_input_fetch_cycles(stream_debug_phase_input_fetch_cycles),
        .debug_phase_setup_cycles(stream_debug_phase_setup_cycles),
        .debug_phase_bin_cycles(stream_debug_phase_bin_cycles),
        .debug_phase_clear_cycles(stream_debug_phase_clear_cycles),
        .debug_phase_tile_fetch_cycles(stream_debug_phase_tile_fetch_cycles),
        .debug_phase_raster_cycles(stream_debug_phase_raster_cycles),
        .debug_phase_write_cycles(stream_debug_phase_write_cycles),
        .debug_phase_axi_read_stall_cycles(
            stream_debug_phase_axi_read_stall_cycles),
        .debug_phase_axi_write_stall_cycles(
            stream_debug_phase_axi_write_stall_cycles),
        .debug_varying_saturations(stream_debug_varying_saturations),
        .debug_error_code(stream_debug_error_code),
        .debug_error_state(stream_debug_error_state),
        .debug_error_tri_index(stream_debug_error_tri_index),
        .debug_error_tile_index(stream_debug_error_tile_index),
        .debug_error_iter_tile_index(stream_debug_error_iter_tile_index),
        .debug_error_list_pos(stream_debug_error_list_pos),
        .debug_error_tile_list_end(stream_debug_error_tile_list_end),
        .debug_error_tile_count(stream_debug_error_tile_count),
        .debug_error_tile_offset(stream_debug_error_tile_offset),
        .debug_error_tile_cursor(stream_debug_error_tile_cursor),
        .debug_error_prefix_sum(stream_debug_error_prefix_sum),
        .debug_error_axi_resp(stream_debug_error_axi_resp),
        .debug_error_list_word(stream_debug_error_list_word),
        .debug_error_list_read_addr(stream_debug_error_list_read_addr),
        .debug_error_setup_read_addr(stream_debug_error_setup_read_addr),
        .debug_error_triangle_count(stream_debug_error_triangle_count),
        .debug_tile_list_write_count(stream_debug_tile_list_write_count),
        .debug_error_tile_list_write_count(
            stream_debug_error_tile_list_write_count),
        .debug_last_tile_list_write_addr(
            stream_debug_last_tile_list_write_addr),
        .debug_last_tile_list_write_word(
            stream_debug_last_tile_list_write_word),
        .debug_small_tile_count(stream_debug_small_tile_count),
        .debug_small_tile_entries(stream_debug_small_tile_entries),
        .debug_ddr_tile_flush_count(stream_debug_ddr_tile_flush_count),
        .debug_ddr_tile_fetch_count(stream_debug_ddr_tile_fetch_count),
        .debug_tile_hist_le4(stream_debug_tile_hist_le4),
        .debug_tile_hist_5_8(stream_debug_tile_hist_5_8),
        .debug_tile_hist_9_16(stream_debug_tile_hist_9_16),
        .debug_tile_hist_17_32(stream_debug_tile_hist_17_32),
        .debug_tile_hist_gt32(stream_debug_tile_hist_gt32),
        .debug_nonempty_tile_count(stream_debug_nonempty_tile_count),
        .debug_tile_entry_total(stream_debug_tile_entry_total),
        .debug_page_write_count(stream_debug_page_write_count),
        .debug_page_alloc_count(stream_debug_page_alloc_count),
        .debug_page_full_count(stream_debug_page_full_count),
        .debug_page_partial_count(stream_debug_page_partial_count),
        .debug_lane0_tiles_dispatched(stream_debug_lane0_tiles_dispatched),
        .debug_lane1_tiles_dispatched(stream_debug_lane1_tiles_dispatched),
        .debug_lane2_tiles_dispatched(stream_debug_lane2_tiles_dispatched),
        .debug_lane3_tiles_dispatched(stream_debug_lane3_tiles_dispatched),
        .debug_lane0_tiles_done(stream_debug_lane0_tiles_done),
        .debug_lane1_tiles_done(stream_debug_lane1_tiles_done),
        .debug_lane2_tiles_done(stream_debug_lane2_tiles_done),
        .debug_lane3_tiles_done(stream_debug_lane3_tiles_done),
        .debug_lane0_busy_cycles(stream_debug_lane0_busy_cycles),
        .debug_lane1_busy_cycles(stream_debug_lane1_busy_cycles),
        .debug_lane2_busy_cycles(stream_debug_lane2_busy_cycles),
        .debug_lane3_busy_cycles(stream_debug_lane3_busy_cycles),
        .debug_lane0_wait_tile_fetch_cycles(
            stream_debug_lane0_wait_tile_fetch_cycles),
        .debug_lane1_wait_tile_fetch_cycles(
            stream_debug_lane1_wait_tile_fetch_cycles),
        .debug_lane2_wait_tile_fetch_cycles(
            stream_debug_lane2_wait_tile_fetch_cycles),
        .debug_lane3_wait_tile_fetch_cycles(
            stream_debug_lane3_wait_tile_fetch_cycles),
        .debug_lane0_wait_writeback_cycles(
            stream_debug_lane0_wait_writeback_cycles),
        .debug_lane1_wait_writeback_cycles(
            stream_debug_lane1_wait_writeback_cycles),
        .debug_lane2_wait_writeback_cycles(
            stream_debug_lane2_wait_writeback_cycles),
        .debug_lane3_wait_writeback_cycles(
            stream_debug_lane3_wait_writeback_cycles),
        .debug_lane0_raster_cycles(stream_debug_lane0_raster_cycles),
        .debug_lane1_raster_cycles(stream_debug_lane1_raster_cycles),
        .debug_lane2_raster_cycles(stream_debug_lane2_raster_cycles),
        .debug_lane3_raster_cycles(stream_debug_lane3_raster_cycles),
        .debug_lane0_writer_cycles(stream_debug_lane0_writer_cycles),
        .debug_lane1_writer_cycles(stream_debug_lane1_writer_cycles),
        .debug_lane2_writer_cycles(stream_debug_lane2_writer_cycles),
        .debug_lane3_writer_cycles(stream_debug_lane3_writer_cycles),
        .debug_lane0_aw_stall_cycles(stream_debug_lane0_aw_stall_cycles),
        .debug_lane1_aw_stall_cycles(stream_debug_lane1_aw_stall_cycles),
        .debug_lane2_aw_stall_cycles(stream_debug_lane2_aw_stall_cycles),
        .debug_lane3_aw_stall_cycles(stream_debug_lane3_aw_stall_cycles),
        .debug_lane0_w_stall_cycles(stream_debug_lane0_w_stall_cycles),
        .debug_lane1_w_stall_cycles(stream_debug_lane1_w_stall_cycles),
        .debug_lane2_w_stall_cycles(stream_debug_lane2_w_stall_cycles),
        .debug_lane3_w_stall_cycles(stream_debug_lane3_w_stall_cycles),
        .debug_rd_arb_lane0_grants(stream_debug_rd_arb_lane0_grants),
        .debug_rd_arb_lane1_grants(stream_debug_rd_arb_lane1_grants),
        .debug_rd_arb_lane2_grants(stream_debug_rd_arb_lane2_grants),
        .debug_rd_arb_lane3_grants(stream_debug_rd_arb_lane3_grants),
        .debug_wr_arb_lane0_grants(stream_debug_wr_arb_lane0_grants),
        .debug_wr_arb_lane1_grants(stream_debug_wr_arb_lane1_grants),
        .debug_wr_arb_lane2_grants(stream_debug_wr_arb_lane2_grants),
        .debug_wr_arb_lane3_grants(stream_debug_wr_arb_lane3_grants),
        .debug_arb_wait_cycles(stream_debug_arb_wait_cycles),
        .debug_scheduler_max_outstanding(
            stream_debug_scheduler_max_outstanding),
        .debug_tiles_processed(stream_debug_tiles_processed),
        .debug_empty_tiles(stream_debug_empty_tiles),
        .debug_nonempty_tiles(stream_debug_nonempty_tiles),
        .debug_lane0_skipped_write_tiles(
            stream_debug_lane0_skipped_write_tiles),
        .debug_lane1_skipped_write_tiles(
            stream_debug_lane1_skipped_write_tiles),
        .debug_lane2_skipped_write_tiles(
            stream_debug_lane2_skipped_write_tiles),
        .debug_lane3_skipped_write_tiles(
            stream_debug_lane3_skipped_write_tiles),
        .debug_fb_clear_bursts(stream_debug_fb_clear_bursts),
        .debug_fb_clear_beats(stream_debug_fb_clear_beats),
        .debug_frontend_prefetch_requests(
            stream_debug_frontend_prefetch_requests),
        .debug_frontend_prefetch_hits(
            stream_debug_frontend_prefetch_hits),
        .debug_frontend_prefetch_misses(
            stream_debug_frontend_prefetch_misses),
        .debug_frontend_prefetch_completions(
            stream_debug_frontend_prefetch_completions),
        .debug_frontend_prefetch_busy_cycles(
            stream_debug_frontend_prefetch_busy_cycles),
        .debug_frontend_prefetch_wait_cycles(
            stream_debug_frontend_prefetch_wait_cycles),
        .debug_frontend_prefetch_ar_stall_cycles(
            stream_debug_frontend_prefetch_ar_stall_cycles),
        .debug_frontend_prefetch_r_stall_cycles(
            stream_debug_frontend_prefetch_r_stall_cycles),
        .debug_frontend_vertex_cache_hits(
            stream_debug_frontend_vertex_cache_hits),
        .debug_frontend_vertex_cache_misses(
            stream_debug_frontend_vertex_cache_misses),
        .debug_tile_prefetch_current_hits(
            stream_debug_tile_prefetch_current_hits),
        .debug_tile_prefetch_next_hits(
            stream_debug_tile_prefetch_next_hits),
        .debug_tile_prefetch_requests(
            stream_debug_tile_prefetch_requests),
        .debug_tile_prefetch_completions(
            stream_debug_tile_prefetch_completions),
        .debug_tile_prefetch_wait_cycles(
            stream_debug_tile_prefetch_wait_cycles),
        .debug_texture_cache_hits(stream_debug_texture_cache_hits),
        .debug_texture_cache_misses(stream_debug_texture_cache_misses),
        .debug_texture_cache_fills(stream_debug_texture_cache_fills),
        .debug_texture_cache_flushes(stream_debug_texture_cache_flushes),
        .debug_texture_mshr_allocations(
            stream_debug_texture_mshr_allocations),
        .debug_texture_mshr_coalesces(
            stream_debug_texture_mshr_coalesces),
        .debug_texture_hit_under_miss_cycles(
            stream_debug_texture_hit_under_miss_cycles),
        .debug_texture_mshr_max_occupancy(
            stream_debug_texture_mshr_max_occupancy),
        .debug_texture_l2_hits(stream_debug_texture_l2_hits),
        .debug_texture_l2_misses(stream_debug_texture_l2_misses),
        .debug_texture_l2_fills(stream_debug_texture_l2_fills),
        .debug_texture_l2_flushes(stream_debug_texture_l2_flushes),
        .debug_texture_l2_mem_reads(stream_debug_texture_l2_mem_reads),
        .debug_texture_l2_bank_stalls(
            stream_debug_texture_l2_bank_stalls),
        .debug_texture_l2_max_outstanding(
            stream_debug_texture_l2_max_outstanding),
        .debug_texture_l2_parallel_cycles(
            stream_debug_texture_l2_parallel_cycles),
        .debug_texture_context_sum_cycles(
            stream_debug_texture_context_sum_cycles),
        .debug_texture_context_active_cycles(
            stream_debug_texture_context_active_cycles),
        .debug_texture_context_parallel_cycles(
            stream_debug_texture_context_parallel_cycles),
        .debug_texture_context_full_cycles(
            stream_debug_texture_context_full_cycles),
        .debug_texture_context_max_inflight(
            stream_debug_texture_context_max_inflight),
        .debug_setup_cache_hits(stream_debug_setup_cache_hits),
        .debug_setup_cache_misses(stream_debug_setup_cache_misses),
        .debug_setup_cache_fills(stream_debug_setup_cache_fills),
        .debug_setup_cache_coalesced(
            stream_debug_setup_cache_coalesced),
        .debug_perspective_requests(
            stream_debug_perspective_requests),
        .debug_perspective_req_stall_cycles(
            stream_debug_perspective_req_stall_cycles),
        .debug_perspective_rsp_wait_cycles(
            stream_debug_perspective_rsp_wait_cycles),
        .debug_texture_requests(stream_debug_texture_requests),
        .debug_texture_req_stall_cycles(
            stream_debug_texture_req_stall_cycles),
        .debug_texture_rsp_wait_cycles(
            stream_debug_texture_rsp_wait_cycles),
        .debug_setup_req_stall_cycles(
            stream_debug_setup_req_stall_cycles),
        .debug_setup_rsp_wait_cycles(
            stream_debug_setup_rsp_wait_cycles)
    );

    assign debug_lane0_jobs = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane0_tiles_dispatched : 32'd0;
    assign debug_lane1_jobs = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane1_tiles_dispatched : 32'd0;
    assign debug_lane2_jobs = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane2_tiles_dispatched : 32'd0;
    assign debug_lane3_jobs = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane3_tiles_dispatched : 32'd0;
    assign debug_lane0_done = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane0_tiles_done : 32'd0;
    assign debug_lane1_done = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane1_tiles_done : 32'd0;
    assign debug_lane2_done = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane2_tiles_done : 32'd0;
    assign debug_lane3_done = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane3_tiles_done : 32'd0;
    assign debug_arb_lane0_grants = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_wr_arb_lane0_grants : 32'd0;
    assign debug_arb_lane1_grants = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_wr_arb_lane1_grants : 32'd0;
    assign debug_arb_lane2_grants = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_wr_arb_lane2_grants : 32'd0;
    assign debug_arb_lane3_grants = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_wr_arb_lane3_grants : 32'd0;
    assign debug_rd_arb_lane0_grants = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_rd_arb_lane0_grants : 32'd0;
    assign debug_rd_arb_lane1_grants = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_rd_arb_lane1_grants : 32'd0;
    assign debug_rd_arb_lane2_grants = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_rd_arb_lane2_grants : 32'd0;
    assign debug_rd_arb_lane3_grants = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_rd_arb_lane3_grants : 32'd0;
    assign debug_wr_arb_lane0_grants = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_wr_arb_lane0_grants : 32'd0;
    assign debug_wr_arb_lane1_grants = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_wr_arb_lane1_grants : 32'd0;
    assign debug_wr_arb_lane2_grants = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_wr_arb_lane2_grants : 32'd0;
    assign debug_wr_arb_lane3_grants = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_wr_arb_lane3_grants : 32'd0;
    assign debug_tile_list_overflows = 32'd0;
    assign debug_scheduler_max_outstanding =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_scheduler_max_outstanding : 32'd0;
    assign debug_lane0_busy_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane0_busy_cycles : 32'd0;
    assign debug_lane1_busy_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane1_busy_cycles : 32'd0;
    assign debug_lane2_busy_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane2_busy_cycles : 32'd0;
    assign debug_lane3_busy_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane3_busy_cycles : 32'd0;
    assign debug_lane0_wait_tile_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane0_wait_tile_fetch_cycles : 32'd0;
    assign debug_lane1_wait_tile_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane1_wait_tile_fetch_cycles : 32'd0;
    assign debug_lane2_wait_tile_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane2_wait_tile_fetch_cycles : 32'd0;
    assign debug_lane3_wait_tile_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane3_wait_tile_fetch_cycles : 32'd0;
    assign debug_lane0_wait_writeback_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_lane0_wait_writeback_cycles : 32'd0;
    assign debug_lane1_wait_writeback_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_lane1_wait_writeback_cycles : 32'd0;
    assign debug_lane2_wait_writeback_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_lane2_wait_writeback_cycles : 32'd0;
    assign debug_lane3_wait_writeback_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_lane3_wait_writeback_cycles : 32'd0;
    assign debug_lane0_raster_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane0_raster_cycles : 32'd0;
    assign debug_lane1_raster_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane1_raster_cycles : 32'd0;
    assign debug_lane2_raster_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane2_raster_cycles : 32'd0;
    assign debug_lane3_raster_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane3_raster_cycles : 32'd0;
    assign debug_lane0_writer_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane0_writer_cycles : 32'd0;
    assign debug_lane1_writer_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane1_writer_cycles : 32'd0;
    assign debug_lane2_writer_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane2_writer_cycles : 32'd0;
    assign debug_lane3_writer_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane3_writer_cycles : 32'd0;
    assign debug_lane0_aw_stall_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane0_aw_stall_cycles : 32'd0;
    assign debug_lane1_aw_stall_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane1_aw_stall_cycles : 32'd0;
    assign debug_lane2_aw_stall_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane2_aw_stall_cycles : 32'd0;
    assign debug_lane3_aw_stall_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane3_aw_stall_cycles : 32'd0;
    assign debug_lane0_w_stall_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane0_w_stall_cycles : 32'd0;
    assign debug_lane1_w_stall_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane1_w_stall_cycles : 32'd0;
    assign debug_lane2_w_stall_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane2_w_stall_cycles : 32'd0;
    assign debug_lane3_w_stall_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_lane3_w_stall_cycles : 32'd0;
    assign debug_arb_wait_cycles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_arb_wait_cycles : 32'd0;
    assign debug_tiles_processed = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_tiles_processed : 32'd0;
    assign debug_empty_tiles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_empty_tiles : 32'd0;
    assign debug_nonempty_tiles = debug_phase_renderer_mode == 2'd2 ?
        stream_debug_nonempty_tiles : 32'd0;
    wire [31:0] debug_lane0_skipped_write_tiles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_lane0_skipped_write_tiles : 32'd0;
    wire [31:0] debug_lane1_skipped_write_tiles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_lane1_skipped_write_tiles : 32'd0;
    wire [31:0] debug_lane2_skipped_write_tiles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_lane2_skipped_write_tiles : 32'd0;
    wire [31:0] debug_lane3_skipped_write_tiles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_lane3_skipped_write_tiles : 32'd0;
    wire [31:0] debug_fb_clear_bursts =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_fb_clear_bursts : 32'd0;
    wire [31:0] debug_fb_clear_beats =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_fb_clear_beats : 32'd0;
    wire [31:0] debug_frontend_prefetch_requests =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_frontend_prefetch_requests : 32'd0;
    wire [31:0] debug_frontend_prefetch_hits =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_frontend_prefetch_hits : 32'd0;
    wire [31:0] debug_frontend_prefetch_misses =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_frontend_prefetch_misses : 32'd0;
    wire [31:0] debug_frontend_prefetch_completions =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_frontend_prefetch_completions : 32'd0;
    wire [31:0] debug_frontend_prefetch_busy_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_frontend_prefetch_busy_cycles : 32'd0;
    wire [31:0] debug_frontend_prefetch_wait_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_frontend_prefetch_wait_cycles : 32'd0;
    wire [31:0] debug_frontend_prefetch_ar_stall_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_frontend_prefetch_ar_stall_cycles : 32'd0;
    wire [31:0] debug_frontend_prefetch_r_stall_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_frontend_prefetch_r_stall_cycles : 32'd0;
    wire [31:0] debug_frontend_vertex_cache_hits =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_frontend_vertex_cache_hits : 32'd0;
    wire [31:0] debug_frontend_vertex_cache_misses =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_frontend_vertex_cache_misses : 32'd0;
    wire [31:0] debug_tile_prefetch_current_hits =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_tile_prefetch_current_hits : 32'd0;
    wire [31:0] debug_tile_prefetch_next_hits =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_tile_prefetch_next_hits : 32'd0;
    wire [31:0] debug_tile_prefetch_requests =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_tile_prefetch_requests : 32'd0;
    wire [31:0] debug_tile_prefetch_completions =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_tile_prefetch_completions : 32'd0;
    wire [31:0] debug_tile_prefetch_wait_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_tile_prefetch_wait_cycles : 32'd0;
    wire [31:0] debug_texture_cache_hits =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_cache_hits : 32'd0;
    wire [31:0] debug_texture_cache_misses =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_cache_misses : 32'd0;
    wire [31:0] debug_texture_cache_fills =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_cache_fills : 32'd0;
    wire [31:0] debug_texture_cache_flushes =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_cache_flushes : 32'd0;
    wire [31:0] debug_texture_mshr_allocations =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_mshr_allocations : 32'd0;
    wire [31:0] debug_texture_mshr_coalesces =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_mshr_coalesces : 32'd0;
    wire [31:0] debug_texture_hit_under_miss_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_hit_under_miss_cycles : 32'd0;
    wire [31:0] debug_texture_mshr_max_occupancy =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_mshr_max_occupancy : 32'd0;
    wire [31:0] debug_texture_l2_hits =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_l2_hits : 32'd0;
    wire [31:0] debug_texture_l2_misses =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_l2_misses : 32'd0;
    wire [31:0] debug_texture_l2_fills =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_l2_fills : 32'd0;
    wire [31:0] debug_texture_l2_flushes =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_l2_flushes : 32'd0;
    wire [31:0] debug_texture_l2_mem_reads =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_l2_mem_reads : 32'd0;
    wire [31:0] debug_texture_l2_bank_stalls =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_l2_bank_stalls : 32'd0;
    wire [31:0] debug_texture_l2_max_outstanding =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_l2_max_outstanding : 32'd0;
    wire [31:0] debug_texture_l2_parallel_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_l2_parallel_cycles : 32'd0;
    wire [31:0] debug_texture_context_sum_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_context_sum_cycles : 32'd0;
    wire [31:0] debug_texture_context_active_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_context_active_cycles : 32'd0;
    wire [31:0] debug_texture_context_parallel_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_context_parallel_cycles : 32'd0;
    wire [31:0] debug_texture_context_full_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_context_full_cycles : 32'd0;
    wire [31:0] debug_texture_context_max_inflight =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_context_max_inflight : 32'd0;
    wire [31:0] debug_setup_cache_hits =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_setup_cache_hits : 32'd0;
    wire [31:0] debug_setup_cache_misses =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_setup_cache_misses : 32'd0;
    wire [31:0] debug_setup_cache_fills =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_setup_cache_fills : 32'd0;
    wire [31:0] debug_setup_cache_coalesced =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_setup_cache_coalesced : 32'd0;
    wire [31:0] debug_perspective_requests =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_perspective_requests : 32'd0;
    wire [31:0] debug_perspective_req_stall_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_perspective_req_stall_cycles : 32'd0;
    wire [31:0] debug_perspective_rsp_wait_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_perspective_rsp_wait_cycles : 32'd0;
    wire [31:0] debug_texture_requests =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_requests : 32'd0;
    wire [31:0] debug_texture_req_stall_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_req_stall_cycles : 32'd0;
    wire [31:0] debug_texture_rsp_wait_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_texture_rsp_wait_cycles : 32'd0;
    wire [31:0] debug_setup_req_stall_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_setup_req_stall_cycles : 32'd0;
    wire [31:0] debug_setup_rsp_wait_cycles =
        debug_phase_renderer_mode == 2'd2 ?
            stream_debug_setup_rsp_wait_cycles : 32'd0;

    // Register the AXI owner across each engine's one-cycle START state.  The
    // engine accepts start on the same edge that its owner bit becomes active,
    // cutting the top-level render FSM out of the downstream AXI ready cone.
    assign stream_read_active = stream_axi_active_q;
    assign stream_write_active = stream_read_active;
    assign geometry_active = geometry_axi_active_q && !geometry_done_raw;
    assign present_active = present_axi_active_q;

    // Keep the stream renderer's AR handshake local.  The shared output
    // queue can be physically distant from the four raster backends; feeding
    // its READY signal directly into them creates a long global control cone.
    mygpu_elastic_fifo2 #(
        .WIDTH(AXI_ADDR_PAYLOAD_WIDTH)
    ) stream_m_axi_ar_source_slice (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .s_data({stream_m_axi_arid, stream_m_axi_araddr,
                 stream_m_axi_arlen, stream_m_axi_arsize,
                 stream_m_axi_arburst, stream_m_axi_arlock,
                 stream_m_axi_arcache, stream_m_axi_arprot,
                 stream_m_axi_arqos}),
        .s_valid(stream_m_axi_arvalid),
        .s_ready(stream_m_axi_arready),
        .m_data(stream_m_axi_ar_slice_data),
        .m_valid(stream_m_axi_ar_slice_valid),
        .m_ready(stream_m_axi_ar_slice_ready)
    );
    assign {stream_buffered_m_axi_arid, stream_buffered_m_axi_araddr,
            stream_buffered_m_axi_arlen, stream_buffered_m_axi_arsize,
            stream_buffered_m_axi_arburst, stream_buffered_m_axi_arlock,
            stream_buffered_m_axi_arcache, stream_buffered_m_axi_arprot,
            stream_buffered_m_axi_arqos} = stream_m_axi_ar_slice_data;

    // Keep the renderer's AW arbitration and framebuffer-clear state local to
    // the renderer, just like its AR and W channels. Without this source
    // queue, the clear/blit selection cone reached the top-level AW slice in
    // one 400 MHz cycle after placement.
    mygpu_elastic_fifo2 #(
        .WIDTH(AXI_ADDR_PAYLOAD_WIDTH),
        // Give the frontend FSM a colocatable, cycle-identical READY source.
        // The storage-side copy remains local to the AXI source slice.
        .READY_REPLICA(1)
    ) stream_m_axi_aw_source_slice (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .s_data({stream_m_axi_awid, stream_m_axi_awaddr,
                 stream_m_axi_awlen, stream_m_axi_awsize,
                 stream_m_axi_awburst, stream_m_axi_awlock,
                 stream_m_axi_awcache, stream_m_axi_awprot,
                 stream_m_axi_awqos}),
        .s_valid(stream_m_axi_awvalid),
        .s_ready(stream_m_axi_awready),
        .s_ready_replica(stream_m_axi_awready_frontend),
        .m_data(stream_m_axi_aw_slice_data),
        .m_valid(stream_m_axi_aw_slice_valid),
        .m_ready(stream_m_axi_aw_slice_ready)
    );
    assign {stream_buffered_m_axi_awid, stream_buffered_m_axi_awaddr,
            stream_buffered_m_axi_awlen, stream_buffered_m_axi_awsize,
            stream_buffered_m_axi_awburst, stream_buffered_m_axi_awlock,
            stream_buffered_m_axi_awcache, stream_buffered_m_axi_awprot,
            stream_buffered_m_axi_awqos} = stream_m_axi_aw_slice_data;

    // The renderer contains several independent write producers. Buffer its
    // wide W channel before the top-level geometry/present arbiter so their
    // selection logic cannot be folded into one 400 MHz data path. Capture
    // free payload slots locally so renderer WVALID only commits occupancy.
    mygpu_elastic_fifo2 #(
        .WIDTH(AXI_WRITE_PAYLOAD_WIDTH),
        .PAYLOAD_CONTROL_REPLICAS(4),
        .CAPTURE_FREE_SLOT(1)
    ) stream_m_axi_w_source_slice (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .s_data({stream_m_axi_wdata, stream_m_axi_wstrb,
                 stream_m_axi_wlast}),
        .s_valid(stream_m_axi_wvalid),
        .s_ready(stream_m_axi_wready),
        .m_data(stream_m_axi_w_slice_data),
        .m_valid(stream_m_axi_w_slice_valid),
        .m_ready(stream_m_axi_w_slice_ready)
    );
    assign {stream_buffered_m_axi_wdata, stream_buffered_m_axi_wstrb,
            stream_buffered_m_axi_wlast} = stream_m_axi_w_slice_data;

    assign selected_m_axi_araddr = geometry_ar_selected ?
        geometry_m_axi_araddr :
        (present_active ? present_m_axi_araddr :
         (stream_read_active ? stream_buffered_m_axi_araddr :
          cmd_m_axi_araddr));
    assign selected_m_axi_arvalid = geometry_ar_selected ?
        geometry_m_axi_arvalid :
        (present_active ? present_m_axi_arvalid :
         (stream_read_active ? stream_m_axi_ar_slice_valid :
          cmd_m_axi_arvalid));
    assign selected_m_axi_rready = present_active ? present_m_axi_rready :
        (stream_read_active ? stream_m_axi_rready : cmd_m_axi_rready);
    assign stream_m_axi_ar_slice_ready =
        stream_read_active && !present_active && !geometry_ar_selected ?
            selected_m_axi_arready : 1'b0;
    assign geometry_m_axi_arready = geometry_ar_selected ?
        selected_m_axi_arready : 1'b0;
    assign present_m_axi_arready = present_active ?
        selected_m_axi_arready : 1'b0;

    assign selected_m_axi_awid = present_active ?
        present_m_axi_awid : stream_buffered_m_axi_awid;
    assign selected_m_axi_awaddr = present_active ?
        present_m_axi_awaddr : stream_buffered_m_axi_awaddr;
    assign selected_m_axi_awlen = present_active ?
        present_m_axi_awlen : stream_buffered_m_axi_awlen;
    assign selected_m_axi_awsize = present_active ?
        present_m_axi_awsize : stream_buffered_m_axi_awsize;
    assign selected_m_axi_awburst = present_active ?
        present_m_axi_awburst : stream_buffered_m_axi_awburst;
    assign selected_m_axi_awlock = present_active ?
        present_m_axi_awlock : stream_buffered_m_axi_awlock;
    assign selected_m_axi_awcache = present_active ?
        present_m_axi_awcache : stream_buffered_m_axi_awcache;
    assign selected_m_axi_awprot = present_active ?
        present_m_axi_awprot : stream_buffered_m_axi_awprot;
    assign selected_m_axi_awqos = present_active ?
        present_m_axi_awqos : stream_buffered_m_axi_awqos;
    assign selected_m_axi_awvalid = present_active ? present_m_axi_awvalid :
        (stream_write_active ? stream_m_axi_aw_slice_valid : 1'b0);
    assign selected_m_axi_wdata = present_active ? present_m_axi_wdata :
        stream_buffered_m_axi_wdata;
    assign selected_m_axi_wstrb = present_active ? present_m_axi_wstrb :
        stream_buffered_m_axi_wstrb;
    assign selected_m_axi_wlast = present_active ? present_m_axi_wlast :
        stream_buffered_m_axi_wlast;
    assign selected_m_axi_wvalid = present_active ? present_m_axi_wvalid :
        (stream_write_active ? stream_m_axi_w_slice_valid : 1'b0);
    assign selected_m_axi_bready = present_active ? present_m_axi_bready :
        (stream_write_active ? stream_m_axi_bready : 1'b0);
    assign present_m_axi_awready = present_active ?
        selected_m_axi_awready : 1'b0;
    assign present_m_axi_wready = present_active ?
        selected_m_axi_wready : 1'b0;
    assign stream_m_axi_aw_slice_ready = stream_write_active ?
        selected_m_axi_awready : 1'b0;
    assign stream_m_axi_w_slice_ready = stream_write_active ?
        selected_m_axi_wready : 1'b0;
    assign stream_m_axi_bresp = selected_m_axi_bresp;
    assign stream_m_axi_bvalid = stream_write_active ?
        selected_m_axi_bvalid : 1'b0;

    // The engine arbiter spans most of the raster hierarchy while the memory
    // clock converter sits at the edge of the design.  Two-entry elastic
    // queues keep both the wide payload and READY paths local on each side.
    mygpu_elastic_fifo2 #(
        .WIDTH(AXI_ADDR_PAYLOAD_WIDTH)
    ) m_axi_aw_slice (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .s_data({selected_m_axi_awid, selected_m_axi_awaddr,
                 selected_m_axi_awlen, selected_m_axi_awsize,
                 selected_m_axi_awburst, selected_m_axi_awlock,
                 selected_m_axi_awcache, selected_m_axi_awprot,
                 selected_m_axi_awqos}),
        .s_valid(selected_m_axi_awvalid),
        .s_ready(selected_m_axi_awready),
        .m_data(m_axi_aw_slice_data),
        .m_valid(m_axi_awvalid),
        .m_ready(m_axi_awready)
    );
    assign {m_axi_awid, m_axi_awaddr, m_axi_awlen, m_axi_awsize,
            m_axi_awburst, m_axi_awlock, m_axi_awcache, m_axi_awprot,
            m_axi_awqos} = m_axi_aw_slice_data;

    mygpu_elastic_fifo2 #(
        .WIDTH(AXI_WRITE_PAYLOAD_WIDTH)
    ) m_axi_w_slice (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .s_data({selected_m_axi_wdata, selected_m_axi_wstrb,
                 selected_m_axi_wlast}),
        .s_valid(selected_m_axi_wvalid),
        .s_ready(selected_m_axi_wready),
        .m_data(m_axi_w_slice_data),
        .m_valid(m_axi_wvalid),
        .m_ready(m_axi_wready)
    );
    assign {m_axi_wdata, m_axi_wstrb, m_axi_wlast} = m_axi_w_slice_data;

    // Buffer write responses at the external AXI boundary.  Without this
    // slice, BREADY runs combinationally through every framebuffer writer and
    // the owner mux into the AXI clock converter.  The two-entry queue keeps
    // one response per cycle while removing that cross-core timing path.
    mygpu_elastic_fifo2 #(
        .WIDTH(AXI_WRITE_RESPONSE_WIDTH),
        .CIRCULAR_PAYLOAD(1)
    ) m_axi_b_slice (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .s_data({m_axi_bid, m_axi_bresp}),
        .s_valid(m_axi_bvalid),
        .s_ready(m_axi_bready),
        .m_data(m_axi_b_slice_data),
        .m_valid(selected_m_axi_bvalid),
        .m_ready(selected_m_axi_bready)
    );
    assign {routed_m_axi_bid, selected_m_axi_bresp} =
        m_axi_b_slice_data;

    mygpu_elastic_fifo2 #(
        .WIDTH(AXI_ADDR_PAYLOAD_WIDTH)
    ) m_axi_ar_slice (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .s_data({selected_m_axi_arid, selected_m_axi_araddr,
                 selected_m_axi_arlen, selected_m_axi_arsize,
                 selected_m_axi_arburst, selected_m_axi_arlock,
                 selected_m_axi_arcache, selected_m_axi_arprot,
                 selected_m_axi_arqos}),
        .s_valid(selected_m_axi_arvalid),
        .s_ready(selected_m_axi_arready),
        .m_data(m_axi_ar_slice_data),
        .m_valid(m_axi_arvalid),
        .m_ready(m_axi_arready)
    );
    assign {m_axi_arid, m_axi_araddr, m_axi_arlen, m_axi_arsize,
            m_axi_arburst, m_axi_arlock, m_axi_arcache, m_axi_arprot,
            m_axi_arqos} = m_axi_ar_slice_data;

    // DDR responses arrive from a clock-converter FIFO at the edge of the
    // design. End that physical path at a local elastic register before ID
    // routing, descriptor validation, and the renderer state machines.
    mygpu_elastic_fifo2 #(
        .WIDTH(AXI_READ_PAYLOAD_WIDTH),
        .PAYLOAD_CONTROL_REPLICAS(4),
        .CIRCULAR_PAYLOAD(1)
    ) m_axi_r_slice (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .s_data({m_axi_rid, m_axi_rdata, m_axi_rresp, m_axi_rlast}),
        .s_valid(m_axi_rvalid),
        .s_ready(m_axi_rready),
        .m_data(m_axi_r_slice_data),
        .m_valid(m_axi_r_slice_valid),
        .m_ready(m_axi_r_slice_ready)
    );
    assign {routed_m_axi_rid, routed_m_axi_rdata, routed_m_axi_rresp,
            routed_m_axi_rlast} = m_axi_r_slice_data;
    assign routed_m_axi_rvalid = m_axi_r_slice_valid;

    // Terminate the shared response-owner cone at a local geometry queue.
    // Its registered occupancy, rather than stream_axi_active_q, drives the
    // wide draw/MVP register enables in the frontend.
    mygpu_elastic_fifo2 #(
        .WIDTH(AXI_READ_PAYLOAD_WIDTH),
        .PAYLOAD_CONTROL_REPLICAS(4),
        .CIRCULAR_PAYLOAD(1)
    ) geometry_m_axi_r_slice (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .s_data({routed_m_axi_rid, routed_m_axi_rdata,
                 routed_m_axi_rresp, routed_m_axi_rlast}),
        .s_valid(geometry_read_response),
        .s_ready(geometry_m_axi_r_slice_input_ready),
        .m_data(geometry_m_axi_r_slice_data),
        .m_valid(geometry_m_axi_rvalid_routed),
        .m_ready(geometry_m_axi_rready)
    );
    assign {geometry_buffered_m_axi_rid, geometry_buffered_m_axi_rdata,
            geometry_buffered_m_axi_rresp, geometry_buffered_m_axi_rlast} =
        geometry_m_axi_r_slice_data;
    assign stream_m_axi_rvalid_routed = routed_m_axi_rvalid &&
        stream_read_active && !geometry_read_response;
    assign m_axi_r_slice_ready = geometry_read_response ?
        geometry_m_axi_r_slice_input_ready : selected_m_axi_rready;

    wire control_read_request_valid_raw;
    wire control_read_request_ready_raw;
    wire control_read_response_ready_gpu;
    wire [ADDR_WIDTH-1:0] control_read_addr_raw;
    // Banks 0 and 1 contain operational status. Physical bank 2 is mapped to
    // logical bank 5 for geometry counts and diagnostic capability bits.
    // Bank 5 also exposes probes in the low-clock debug build only.
    // Performance-counter banks stay unobservable in both builds.
    localparam integer CONTROL_READ_BANKS = 3;
    localparam integer CONTROL_READ_GEOMETRY_BANK = 2;
    wire [CONTROL_READ_BANKS*DATA_WIDTH-1:0]
        control_read_bank_data_comb;
    wire control_read_bank_capture;
    wire [ADDR_WIDTH-1:0] control_read_bank_addr;
    wire control_read_response_valid;
    wire [DATA_WIDTH-1:0] control_read_response_data;
    wire control_write_strobe_raw;
    wire [ADDR_WIDTH-1:0] control_write_addr_raw;
    wire [DATA_WIDTH-1:0] control_write_data_raw;
    wire [STRB_WIDTH-1:0] control_write_strb_raw;
    wire control_write_hit_raw;
    reg control_write_strobe_q;
    reg [ADDR_WIDTH-1:0] control_write_addr_q;
    reg [DATA_WIDTH-1:0] control_write_data_q;
    reg [STRB_WIDTH-1:0] control_write_strb_q;
    reg control_write_hit_q;
    wire control_write_strobe = control_write_strobe_q;
    wire [ADDR_WIDTH-1:0] control_write_addr = control_write_addr_q;
    wire [DATA_WIDTH-1:0] control_write_data = control_write_data_q;
    wire [STRB_WIDTH-1:0] control_write_strb = control_write_strb_q;
    wire control_write_hit = control_write_hit_q;

    mygpu_axi_control_cdc #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .S_AXI_ID_WIDTH(S_AXI_ID_WIDTH),
        .CONTROL_OFFSET(CONTROL_OFFSET),
        .CONTROL_ALIAS(CONTROL_ALIAS)
    ) axi_control_cdc (
        .control_clk(s_axi_aclk),
        .control_resetn(s_axi_aresetn),
        .gpu_clk(gpu_clk),
        .gpu_resetn(gpu_resetn_local),
        .s_axi_awid(s_axi_awid),
        .s_axi_awaddr(s_axi_awaddr),
        .s_axi_awlen(s_axi_awlen),
        .s_axi_awsize(s_axi_awsize),
        .s_axi_awburst(s_axi_awburst),
        .s_axi_awlock(s_axi_awlock),
        .s_axi_awcache(s_axi_awcache),
        .s_axi_awprot(s_axi_awprot),
        .s_axi_awqos(s_axi_awqos),
        .s_axi_awvalid(s_axi_awvalid),
        .s_axi_awready(s_axi_awready),
        .s_axi_wdata(s_axi_wdata),
        .s_axi_wstrb(s_axi_wstrb),
        .s_axi_wlast(s_axi_wlast),
        .s_axi_wvalid(s_axi_wvalid),
        .s_axi_wready(s_axi_wready),
        .s_axi_bid(s_axi_bid),
        .s_axi_bresp(s_axi_bresp),
        .s_axi_bvalid(s_axi_bvalid),
        .s_axi_bready(s_axi_bready),
        .s_axi_arid(s_axi_arid),
        .s_axi_araddr(s_axi_araddr),
        .s_axi_arlen(s_axi_arlen),
        .s_axi_arsize(s_axi_arsize),
        .s_axi_arburst(s_axi_arburst),
        .s_axi_arlock(s_axi_arlock),
        .s_axi_arcache(s_axi_arcache),
        .s_axi_arprot(s_axi_arprot),
        .s_axi_arqos(s_axi_arqos),
        .s_axi_arvalid(s_axi_arvalid),
        .s_axi_arready(s_axi_arready),
        .s_axi_rid(s_axi_rid),
        .s_axi_rdata(s_axi_rdata),
        .s_axi_rresp(s_axi_rresp),
        .s_axi_rlast(s_axi_rlast),
        .s_axi_rvalid(s_axi_rvalid),
        .s_axi_rready(s_axi_rready),
        .gpu_control_write_valid(control_write_strobe_raw),
        .gpu_control_write_ready(1'b1),
        .gpu_control_write_hit(control_write_hit_raw),
        .gpu_control_write_addr(control_write_addr_raw),
        .gpu_control_write_data(control_write_data_raw),
        .gpu_control_write_strb(control_write_strb_raw),
        .gpu_control_read_request_valid(control_read_request_valid_raw),
        .gpu_control_read_request_ready(control_read_request_ready_raw),
        .gpu_control_read_request_addr(control_read_addr_raw),
        .gpu_control_read_response_valid(control_read_response_valid),
        .gpu_control_read_response_ready(control_read_response_ready_gpu),
        .gpu_control_read_response_data(control_read_response_data)
    );

    mygpu_control_read_engine #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .BANK_COUNT(CONTROL_READ_BANKS),
        .SPARSE_BANK_ENABLE(1),
        .SPARSE_BANK_LOGICAL(3'd5),
        .SPARSE_BANK_PHYSICAL(CONTROL_READ_GEOMETRY_BANK)
    ) control_read_engine (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .request_valid(control_read_request_valid_raw),
        .request_ready(control_read_request_ready_raw),
        .request_addr(control_read_addr_raw),
        .response_valid(control_read_response_valid),
        .response_ready(control_read_response_ready_gpu),
        .response_data(control_read_response_data),
        .bank_capture(control_read_bank_capture),
        .bank_addr(control_read_bank_addr),
        .bank_data(control_read_bank_data_comb)
    );

    // Register the GPU-side control transaction after the async FIFO. This
    // preserves one write per clock while keeping FIFO BRAM decode out of the
    // architectural control-register enables at 400 MHz.
    always @(posedge gpu_clk) begin
        if (!gpu_resetn_local)
            control_write_strobe_q <= 1'b0;
        else
            control_write_strobe_q <= control_write_strobe_raw;
    end

    // Payload is ignored whenever control_write_strobe_q is low, so it does
    // not need reset and cannot inherit the reset fanout as a clock enable.
    always @(posedge gpu_clk) begin
        control_write_hit_q <= control_write_hit_raw;
        control_write_addr_q <= control_write_addr_raw;
        control_write_data_q <= control_write_data_raw;
        control_write_strb_q <= control_write_strb_raw;
    end

    wire control_write_valid = control_write_strobe && control_write_hit;
    wire [127:0] vertex_light_readback;
    mygpu_vertex_lighting_mmio vertex_lighting_mmio (
        .clk(gpu_clk), .resetn(gpu_resetn_local),
        .write_valid(control_write_valid), .write_offset(control_write_addr[11:0]),
        .write_data(control_write_data), .write_strobe(control_write_strb),
        .readback(vertex_light_readback)
    );
    generate
    if (CORRUPTION_DEBUG_ENABLED != 0) begin : corruption_debug_regs
        reg [31:0] probe_config_q;
        reg trace_enable_q;
        assign fragment_probe_config = probe_config_q;
        assign geometry_trace_enable = trace_enable_q;
        assign fragment_probe_config_write = control_write_valid &&
            control_write_addr[11:4] == 8'h53 && |control_write_strb[3:0];

        always @(posedge gpu_clk) begin
            if (!gpu_resetn_local) begin
                probe_config_q <= 32'd0;
                trace_enable_q <= 1'b0;
            end else begin
                if (fragment_probe_config_write) begin
                    if (control_write_strb[0])
                        probe_config_q[7:0] <= control_write_data[7:0];
                    if (control_write_strb[1])
                        probe_config_q[15:8] <= control_write_data[15:8];
                    if (control_write_strb[2])
                        probe_config_q[23:16] <= control_write_data[23:16];
                    if (control_write_strb[3])
                        probe_config_q[31:24] <= control_write_data[31:24];
                end
                // 0x524 is word 1 of the 128-bit control beat.
                if (control_write_valid && control_write_addr[11:4] == 8'h52 &&
                    control_write_strb[4])
                    trace_enable_q <= control_write_data[32];
            end
        end
    end else begin : no_corruption_debug_regs
        assign fragment_probe_config = 32'd0;
        assign geometry_trace_enable = 1'b0;
        assign fragment_probe_config_write = 1'b0;
    end
    endgenerate
    wire control_regs_write_valid =
        control_write_valid && control_write_addr[11:8] == 4'h0;
    wire control_write_busy_violation =
        control_regs_write_valid && (render_busy || start_pending) &&
        control_write_addr[7:4] == 4'h4;
    wire render_start_accept = (render_state == RST_IDLE) && start_pending;
    wire command_buffer_start_error =
        render_start_accept && !command_buffer_mode;
    wire [2:0] cmd_div_trial =
        {cmd_div_remainder, cmd_dividend[31]};
    wire cmd_div_bit = cmd_div_trial >= 3'd3;
    wire [1:0] cmd_div_next_remainder = cmd_div_bit ?
        cmd_div_trial - 3'd3 : cmd_div_trial[1:0];
    wire [31:0] cmd_div_next_quotient =
        {cmd_div_quotient[30:0], cmd_div_bit};
    wire command_format_error =
        render_state == RST_CMD_FETCH_AR && cmd_bytes_remaining == 0 &&
        !model_geometry_mode &&
        (FURY_PROFILE != 0 || !pretransformed_geometry_mode);
    wire command_target_error =
        render_state == RST_CMD_FETCH_AR && cmd_bytes_remaining == 0 &&
        (!cmd_framebuffer_valid || !cmd_present_valid);
    wire render_done_valid = (render_state == RST_DONE);
    wire render_state_valid =
        render_state == RST_IDLE ||
        render_state == RST_DONE ||
        (render_state >= RST_CMD_HEADER_AR &&
         render_state <= RST_CMD_FETCH_DECIDE) ||
        (render_state >= RST_STREAM_START &&
         render_state <= RST_PRESENT_WAIT);
    wire render_state_invalid = !render_state_valid;
    wire cmd_header_r_active =
        (render_state == RST_CMD_HEADER_R) && cmd_m_axi_r_hs;
    wire cmd_header_invalid_raw =
        cmd_header_r_active &&
        (routed_m_axi_rresp != AXI_RESP_OKAY ||
         routed_m_axi_rdata[31:0] != CMD_MAGIC ||
         routed_m_axi_rdata[63:32] != CMD_ABI_VERSION ||
         routed_m_axi_rdata[95:64] < 32'd32 ||
         routed_m_axi_rdata[95:64] > command_size_bytes ||
         routed_m_axi_rdata[67:64] != 4'd0);
    wire cmd_header_commit_active =
        render_state == RST_CMD_HEADER_COMMIT;
    wire cmd_header_invalid =
        cmd_header_commit_active && cmd_header_invalid_q;
    wire cmd_header_valid_raw =
        cmd_header_commit_active && !cmd_header_invalid_q;

    // Header checks terminate at a register before they drive cmd_ptr and the
    // parser state. This is the command-front-end pipeline boundary.
    always @(posedge gpu_clk) begin
        if (!gpu_resetn_local) begin
            cmd_header_size_q <= 32'd0;
            cmd_header_invalid_q <= 1'b0;
        end else if (cmd_header_r_active) begin
            cmd_header_size_q <= routed_m_axi_rdata[95:64];
            cmd_header_invalid_q <= cmd_header_invalid_raw;
        end else if (cmd_header_commit_active) begin
            cmd_header_invalid_q <= 1'b0;
        end
    end

    wire cmd_fetch_r_active =
        (render_state == RST_CMD_FETCH_R) && cmd_m_axi_r_hs;
    wire cmd_fetch_r_invalid_raw =
        cmd_fetch_r_active &&
        (routed_m_axi_rresp != AXI_RESP_OKAY ||
         routed_m_axi_rdata[63:32] < 32'd16 ||
         routed_m_axi_rdata[63:32] > 32'd32 ||
         routed_m_axi_rdata[35:32] != 4'd0 ||
         routed_m_axi_rdata[63:32] > cmd_bytes_remaining);
    wire cmd_fetch_decide_active =
        render_state == RST_CMD_FETCH_DECIDE;
    wire cmd_fetch_r_invalid =
        cmd_fetch_decide_active && cmd_fetch_invalid_q;
    wire cmd_fetch_r_small =
        cmd_fetch_decide_active && !cmd_fetch_invalid_q &&
        !cmd_fetch_two_beats_q;
    wire cmd_fetch_r_unknown_small =
        cmd_fetch_r_small &&
        cmd_type != CMD_END &&
        cmd_type != CMD_CLEAR_COLOR &&
        cmd_type != CMD_FENCE;
    wire cmd_clear_color_valid_raw =
        cmd_fetch_r_small && cmd_type == CMD_CLEAR_COLOR;

    // AXI response and bounds checks terminate before they select the next
    // parser state or enable architectural payload registers. This prevents
    // cmd_bytes_remaining from driving a wide, global error/clear cone.
    always @(posedge gpu_clk) begin
        if (!gpu_resetn_local) begin
            cmd_fetch_invalid_q <= 1'b0;
            cmd_fetch_two_beats_q <= 1'b0;
        end else if (cmd_fetch_r_active) begin
            cmd_fetch_invalid_q <= cmd_fetch_r_invalid_raw;
            // Only 16 and 32 bytes pass the full length checks above.
            // Bit 5 of the accepted length distinguishes them in DECIDE.
            cmd_fetch_two_beats_q <= routed_m_axi_rdata[37];
        end else if (cmd_fetch_decide_active) begin
            cmd_fetch_invalid_q <= 1'b0;
            cmd_fetch_two_beats_q <= 1'b0;
        end
    end

    wire cmd_fetch2_validate_active =
        render_state == RST_CMD_FETCH2_VALIDATE;
    wire cmd_fetch2_bind_vertex_invalid =
        (cmd_type == CMD_BIND_VERTEX_BUFFER) &&
        !((cmd_beat1[95:64] == VERTEX_MODEL_XYZ_Q16_16 &&
           cmd_beat1[31:0] == 32'd32) ||
          (FURY_PROFILE == 0 &&
           cmd_beat1[95:64] == VERTEX_SCREEN_XYZI32 &&
           cmd_beat1[31:0] == 32'd16));
    wire cmd_fetch2_bind_index_invalid =
        (cmd_type == CMD_BIND_INDEX_BUFFER) &&
        !(cmd_beat1[63:32] == INDEX_DRAW_ARRAYS_V1 ||
          (FURY_PROFILE == 0 &&
           cmd_beat1[63:32] == INDEX_TRI16_COLOR32));
    wire cmd_fetch2_bind_texture_invalid =
        (cmd_type == CMD_BIND_TEXTURE_TABLE) &&
        (cmd_beat1[31:0] == 32'd0 ||
         cmd_beat1[31:0] > 32'd4096 ||
         cmd_beat1[63:32] != 32'd16 ||
         cmd_beat1[95:64] == 32'd0 ||
         cmd_beat1[127:96] != TEXTURE_DESCRIPTOR_V1 ||
         cmd_beat0[67:64] != 4'b0000);
    wire cmd_fetch2_framebuffer_invalid =
        (cmd_type == CMD_SET_FRAMEBUFFER) &&
        (cmd_framebuffer_valid || cmd_beat0[127] ||
         cmd_beat1[31:0] == 32'd0 ||
         cmd_beat1[31:0] > FB_WIDTH ||
         cmd_beat1[3:0] != 4'd0 ||
         cmd_beat1[63:32] == 32'd0 ||
         cmd_beat1[63:32] > FB_HEIGHT ||
         cmd_beat1[35:32] != 4'd0 ||
         cmd_beat1[95:64] != (cmd_beat1[31:0] << 2) ||
         cmd_beat1[127:96] != 32'd0);
    wire cmd_fetch2_present_invalid =
        (cmd_type == CMD_SET_PRESENT_TARGET) &&
        (!cmd_framebuffer_valid || cmd_present_valid ||
         cmd_beat0[127] || cmd_beat0[67:64] != 4'd0 ||
         cmd_beat1[31:0] == 32'd0 ||
         cmd_beat1[31:0] > PRESENT_WIDTH ||
         cmd_beat1[31:0] != cmd_framebuffer_width ||
         cmd_beat1[63:32] == 32'd0 ||
         cmd_beat1[63:32] > PRESENT_HEIGHT ||
         cmd_beat1[63:32] > cmd_framebuffer_height ||
         cmd_framebuffer_height - cmd_beat1[63:32] >= 16 ||
         cmd_beat1[95:64] < (cmd_beat1[31:0] << 2) ||
         cmd_beat1[95:64] > PRESENT_STRIDE_BYTES ||
         cmd_beat1[69:64] != 6'd0 ||
         cmd_beat1[127:96] != 32'd0);
    wire cmd_fetch2_unknown =
        cmd_type != CMD_SET_FRAMEBUFFER &&
        cmd_type != CMD_SET_PRESENT_TARGET &&
        cmd_type != CMD_BIND_VERTEX_BUFFER &&
        cmd_type != CMD_BIND_INDEX_BUFFER &&
        cmd_type != CMD_BIND_TEXTURE_TABLE &&
        cmd_type != CMD_DRAW_INDEXED &&
        cmd_type != CMD_FENCE;
    wire cmd_fetch2_validate_error_raw =
        cmd_fetch2_validate_active &&
        (cmd_beat1_resp != AXI_RESP_OKAY ||
         cmd_fetch2_bind_vertex_invalid ||
         cmd_fetch2_bind_index_invalid ||
         cmd_fetch2_bind_texture_invalid ||
         cmd_fetch2_framebuffer_invalid ||
         cmd_fetch2_present_invalid ||
         cmd_fetch2_unknown);
    (* DONT_TOUCH = "TRUE" *) reg cmd_fetch2_validate_error_q;
    wire cmd_target_base_valid_raw =
        render_state == RST_CMD_FETCH2_COMMIT &&
        cmd_type == CMD_SET_FRAMEBUFFER;
    wire vertex_fetch_error = 1'b0;
    wire prim_fetch0_error = 1'b0;
    wire prim_fetch1_error = 1'b0;

    wire cmd_triangle_count_valid_raw =
        render_state == RST_CMD_DRAW_DIV && cmd_div_count == 6'd31;
    wire [31:0] cmd_triangle_count_status =
        cmd_triangle_count_valid_raw ? cmd_div_next_quotient :
        cmd_triangle_count;

    // Terminate command parsing at a register boundary before updating the
    // architectural control state. In particular, command bounds checking
    // contains a 64-bit add/compare; allowing that decode to drive control
    // register enables directly creates a long global path at 400 MHz.
    (* DONT_TOUCH = "TRUE" *) reg cmd_reset_defaults_valid_q;
    (* DONT_TOUCH = "TRUE" *) reg cmd_clear_color_valid_q;
    reg [31:0] cmd_clear_color_q;
    (* DONT_TOUCH = "TRUE" *) reg cmd_target_base_valid_q;
    reg [63:0] cmd_target_base_q;
    (* DONT_TOUCH = "TRUE" *) reg cmd_triangle_count_valid_q;
    reg [31:0] cmd_triangle_count_q;

    always @(posedge gpu_clk) begin
        if (!gpu_resetn_local) begin
            cmd_reset_defaults_valid_q <= 1'b0;
            cmd_clear_color_valid_q <= 1'b0;
            cmd_clear_color_q <= DEFAULT_CLEAR;
            cmd_target_base_valid_q <= 1'b0;
            cmd_target_base_q <= {DEFAULT_TARGET_HI, DEFAULT_TARGET_LO};
            cmd_triangle_count_valid_q <= 1'b0;
            cmd_triangle_count_q <= 32'd0;
        end else begin
            cmd_reset_defaults_valid_q <= cmd_header_valid_raw;
            cmd_clear_color_valid_q <= cmd_clear_color_valid_raw;
            cmd_target_base_valid_q <= cmd_target_base_valid_raw;
            cmd_triangle_count_valid_q <= cmd_triangle_count_valid_raw;

            if (cmd_clear_color_valid_raw)
                cmd_clear_color_q <= cmd_beat0[95:64];
            if (cmd_target_base_valid_raw)
                cmd_target_base_q <= cmd_beat0[127:64];
            if (cmd_triangle_count_valid_raw)
                cmd_triangle_count_q <= cmd_triangle_count_status;
        end
    end
    wire render_error_event =
        render_state_invalid ||
        command_buffer_start_error ||
        cmd_header_invalid ||
        cmd_fetch_r_invalid ||
        cmd_fetch_r_unknown_small ||
        (render_state == RST_CMD_FETCH2_DECIDE &&
         cmd_fetch2_validate_error_q) ||
        vertex_fetch_error ||
        prim_fetch0_error ||
        prim_fetch1_error ||
        (geometry_active && geometry_error) ||
        command_target_error ||
        command_format_error ||
        stream_renderer_error ||
        (render_state == RST_PRESENT_WAIT && present_error);
    localparam [3:0] FAULT_SOURCE_CONTROL = 4'd1;
    localparam [3:0] FAULT_SOURCE_COMMAND = 4'd2;
    localparam [3:0] FAULT_SOURCE_GEOMETRY = 4'd3;
    localparam [3:0] FAULT_SOURCE_RASTER = 4'd4;
    localparam [3:0] FAULT_SOURCE_PRESENT = 4'd5;
    localparam [3:0] FAULT_SOURCE_STATE = 4'd6;
    wire command_fault_event =
        command_buffer_start_error ||
        cmd_header_invalid ||
        cmd_fetch_r_invalid ||
        cmd_fetch_r_unknown_small ||
        (render_state == RST_CMD_FETCH2_DECIDE &&
         cmd_fetch2_validate_error_q) ||
        vertex_fetch_error ||
        prim_fetch0_error ||
        prim_fetch1_error ||
        command_target_error ||
        command_format_error;
    wire geometry_fault_event = geometry_active && geometry_error;
    wire present_fault_event =
        render_state == RST_PRESENT_WAIT && present_error;
    wire [3:0] render_fault_source =
        render_state_invalid ? FAULT_SOURCE_STATE :
        control_write_busy_violation ? FAULT_SOURCE_CONTROL :
        present_fault_event ? FAULT_SOURCE_PRESENT :
        stream_renderer_error ? FAULT_SOURCE_RASTER :
        geometry_fault_event ? FAULT_SOURCE_GEOMETRY :
        FAULT_SOURCE_COMMAND;
    wire [4:0] command_fault_code =
        command_buffer_start_error ? 5'd1 :
        cmd_header_invalid ? 5'd2 :
        cmd_fetch_r_invalid ? 5'd3 :
        cmd_fetch_r_unknown_small ? 5'd4 :
        (render_state == RST_CMD_FETCH2_DECIDE &&
         cmd_fetch2_validate_error_q) ? 5'd5 :
        vertex_fetch_error ? 5'd6 :
        prim_fetch0_error ? 5'd7 :
        prim_fetch1_error ? 5'd8 :
        command_target_error ? 5'd9 :
        command_format_error ? 5'd10 : 5'd0;
    wire [4:0] render_fault_code =
        stream_renderer_error ? stream_debug_error_code[4:0] :
        geometry_fault_event ? 5'd1 :
        present_fault_event ? 5'd1 :
        render_state_invalid ? 5'd1 :
        control_write_busy_violation ? 5'd1 :
        command_fault_event ? command_fault_code : 5'd0;
    wire [6:0] render_fault_unit_state = stream_renderer_error ?
        stream_debug_error_state[6:0] : 7'd0;
    wire [1:0] render_fault_axi_resp = stream_renderer_error ?
        stream_debug_error_axi_resp[1:0] : 2'd0;
    wire [27:0] render_fault_event_data = {
        1'b1,
        render_fault_source,
        render_fault_code,
        render_fault_unit_state,
        render_fault_axi_resp,
        render_state,
        geometry_fault_event,
        stream_renderer_error,
        present_fault_event
    };
    wire phase_command_fetch_active =
        render_state == RST_CMD_HEADER_AR ||
        render_state == RST_CMD_HEADER_R ||
        render_state == RST_CMD_HEADER_COMMIT ||
        render_state == RST_CMD_FETCH_AR ||
        render_state == RST_CMD_FETCH_R ||
        render_state == RST_CMD_FETCH2_AR ||
        render_state == RST_CMD_FETCH2_R ||
        render_state == RST_CMD_FETCH2_VALIDATE ||
        render_state == RST_CMD_FETCH2_DECIDE ||
        render_state == RST_CMD_FETCH2_COMMIT ||
        render_state == RST_CMD_DRAW_DIV ||
        render_state == RST_CMD_ADVANCE ||
        render_state == RST_CMD_FETCH_DECIDE;
    wire phase_vertex_fetch_active =
        geometry_active && geometry_vertex_phase_active;
    wire phase_primitive_fetch_active =
        geometry_active && geometry_primitive_phase_active;

    mygpu_control_regs #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .STRB_WIDTH(STRB_WIDTH),
        .TRIANGLE_COUNT_WIDTH(32),
        .VERTEX_COUNT_WIDTH(32),
        .MAX_TRIANGLES(HW_BATCH_MAX_TRIANGLES),
        .MAX_VERTICES(HW_BATCH_MAX_VERTICES),
        .DEFAULT_CLEAR(DEFAULT_CLEAR),
        .DEFAULT_TARGET_LO(DEFAULT_TARGET_LO),
        .DEFAULT_TARGET_HI(DEFAULT_TARGET_HI)
    ) control_regs (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .control_write_valid(control_regs_write_valid),
        .control_write_word(control_write_addr[7:4]),
        .control_write_data(control_write_data),
        .control_write_strb(control_write_strb),
        .render_busy(render_busy),
        .render_start_accept(render_start_accept),
        .render_done_valid(render_done_valid),
        .render_done_cycles(render_cycle_counter),
        .control_write_busy_violation(control_write_busy_violation),
        .render_error_event(render_error_event),
        .render_fault_event_data(render_fault_event_data),
        .cmd_reset_defaults_valid(cmd_reset_defaults_valid_q),
        .cmd_clear_color_valid(cmd_clear_color_valid_q),
        .cmd_clear_color(cmd_clear_color_q),
        .cmd_target_base_valid(cmd_target_base_valid_q),
        .cmd_target_base(cmd_target_base_q),
        .cmd_triangle_count_valid(cmd_triangle_count_valid_q),
        .cmd_triangle_count(cmd_triangle_count_q),
        .hw_clear_color(hw_clear_color),
        .hw_triangle_count(hw_triangle_count),
        .target_base_addr(target_base_addr),
        .start_pending(start_pending),
        .render_done(render_done),
        .render_error(render_error),
        .render_fault_syndrome(render_fault_syndrome),
        .done_seq(done_seq),
        .last_render_cycles(last_render_cycles),
        .active_triangle_count(active_triangle_count),
        .indexed_draw_mode(indexed_draw_mode),
        .command_buffer_mode(command_buffer_mode),
        .hw_vertex_count(hw_vertex_count),
        .command_base_addr(command_base_addr),
        .command_size_bytes(command_size_bytes)
    );

    genvar control_read_bank;
    generate
    for (control_read_bank = 0;
         control_read_bank < CONTROL_READ_BANKS;
         control_read_bank = control_read_bank + 1) begin : control_read_banks
    mygpu_control_read_mux #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .CONTROL_OFFSET(CONTROL_OFFSET),
        .CONTROL_ALIAS(CONTROL_ALIAS),
        .RASTER_MAGIC(RASTER_MAGIC),
        .RASTER_VERSION(RASTER_VERSION),
        .RASTER_LANES(RASTER_LANES),
        .GPU_CLOCK_HZ(GPU_CLOCK_HZ),
        .TMU_CLOCK_HZ(TMU_CLOCK_HZ),
        .FURY_PROFILE(FURY_PROFILE),
        .BANKED_READ(1),
        .BANK_INDEX(control_read_bank),
        .BANK_ADDRESS(control_read_bank == CONTROL_READ_GEOMETRY_BANK ?
            5 : control_read_bank),
        .FRAGMENT_PROBE_ENABLE(CORRUPTION_DEBUG_ENABLED),
        .GEOMETRY_TRACE_ENABLE(CORRUPTION_DEBUG_ENABLED)
    ) control_read_mux (
        .clk(gpu_clk),
        .resetn(gpu_resetn_local),
        .capture(control_read_bank_capture),
        .addr(control_read_bank_addr),
        .vertex_light_readback(vertex_light_readback),
        .start_pending(start_pending),
        .render_error(render_error),
        .render_done(render_done),
        .render_busy(render_busy),
        .render_fault_syndrome(FURY_PROFILE != 0 ?
            render_fault_syndrome : 28'd0),
        .done_seq(done_seq),
        .command_buffer_mode(command_buffer_mode),
        .geometry_output_vertex_count(geometry_vertex_count),
        .geometry_output_triangle_count(geometry_triangle_count),
        .geometry_trace_enable(geometry_trace_enable),
        .fragment_probe_config(fragment_probe_config),
        .fragment_probe_status(fragment_probe_status),
        .fragment_probe_details(fragment_probe_details),
        .fragment_probe_triangle(fragment_probe_triangle),
        .fragment_probe_u_over_w(fragment_probe_u_over_w),
        .fragment_probe_v_over_w(fragment_probe_v_over_w),
        .fragment_probe_inv_w(fragment_probe_inv_w),
        .fragment_probe_u(fragment_probe_u),
        .fragment_probe_v(fragment_probe_v),
        .fragment_probe_texel(fragment_probe_texel),
        .fragment_probe_primary(fragment_probe_primary),
        .fragment_probe_destination(fragment_probe_destination),
        .fragment_probe_final(fragment_probe_final),
        .fragment_probe_depth(fragment_probe_depth),
        .fragment_probe_texture_debug(fragment_probe_texture_debug),
        .fragment_probe_reject_status(fragment_probe_reject_status),
        .fragment_probe_reject_triangle(fragment_probe_reject_triangle),
        .fragment_probe_reject_pipeline_state(fragment_probe_reject_pipeline_state),
        .fragment_probe_reject_incoming_depth(fragment_probe_reject_incoming_depth),
        .fragment_probe_reject_stored_depth(fragment_probe_reject_stored_depth),
        .fragment_probe_pipeline_state(fragment_probe_pipeline_state),
        .fragment_probe_texture_index(fragment_probe_texture_index),
        .fragment_probe_u_dx(fragment_probe_u_dx),
        .fragment_probe_u_dy(fragment_probe_u_dy),
        .fragment_probe_u_c(fragment_probe_u_c),
        .fragment_probe_v_dx(fragment_probe_v_dx),
        .fragment_probe_v_dy(fragment_probe_v_dy),
        .fragment_probe_v_c(fragment_probe_v_c),
        .read_data(control_read_bank_data_comb[
            control_read_bank*DATA_WIDTH +: DATA_WIDTH])
    );
    end
    endgenerate

    wire unused_master_inputs = ^routed_m_axi_bid;

    // Keep the command-parser FSM out of the renderer's wide launch enables.
    // Vivado otherwise folds the transient START state into those enables,
    // creating a long parser-to-DSP control path at 400 MHz.
    always @(posedge gpu_clk) begin
        if (!gpu_resetn_local)
            stream_renderer_start_q <= 1'b0;
        else
            stream_renderer_start_q <=
                render_state == RST_STREAM_START ||
                render_state == RST_GEOMETRY_START;
    end

    always @(posedge gpu_clk) begin
        if (!gpu_resetn_local) begin
            render_busy <= 1'b0;
            render_cycle_counter_low <= 32'd0;
            render_cycle_counter_high <= 32'd0;
            stream_axi_active_q <= 1'b0;
            geometry_axi_active_q <= 1'b0;
            present_axi_active_q <= 1'b0;

            render_state <= RST_IDLE;
            cmd_ptr <= 64'd0;
            cmd_ptr_add_action <= CMD_PTR_ACTION_HEADER;
            cmd_bytes_remaining <= 32'd0;
            cmd_beat0 <= 128'd0;
            cmd_beat1 <= 128'd0;
            cmd_beat1_resp <= AXI_RESP_OKAY;
            cmd_fetch2_validate_error_q <= 1'b0;
            cmd_type <= 32'd0;
            cmd_size <= 32'd0;
            cmd_vertex_addr <= 64'd0;
            cmd_primitive_addr <= 64'd0;
            cmd_vertex_count <= 32'd0;
            cmd_triangle_count <= 32'd0;
            cmd_dividend <= 32'd0;
            cmd_div_quotient <= 32'd0;
            cmd_div_remainder <= 2'd0;
            cmd_div_count <= 6'd0;
            cmd_vertex_format <= 32'd0;
            cmd_index_format <= 32'd0;
            cmd_index_count <= 32'd0;
            cmd_texture_descriptor_addr <= 64'd0;
            cmd_texture_descriptor_count <= 32'd0;
            cmd_texture_generation <= 32'd0;
            cmd_texture_valid <= 1'b0;
            cmd_framebuffer_width <= 16'd0;
            cmd_framebuffer_height <= 16'd0;
            cmd_framebuffer_stride <= 32'd0;
            cmd_framebuffer_valid <= 1'b0;
            cmd_present_addr <= 64'd0;
            cmd_present_width <= 16'd0;
            cmd_present_height <= 16'd0;
            cmd_present_stride <= 32'd0;
            cmd_present_valid <= 1'b0;
            stream_launch_vertex_base_addr <= 64'd0;
            stream_launch_vertex_extended_format <= 1'b0;
            stream_launch_primitive_base_addr <= 64'd0;
            stream_launch_vertex_count <= 32'd0;
            stream_launch_triangle_count <= 32'd0;
            stream_launch_geometry_mode <= 1'b0;
            cmd_m_axi_araddr <= {ADDR_WIDTH{1'b0}};
            cmd_m_axi_arvalid <= 1'b0;
            cmd_m_axi_rready <= 1'b0;
            debug_phase_command_fetch_cycles <= 32'd0;
            debug_phase_vertex_fetch_cycles <= 32'd0;
            debug_phase_primitive_fetch_cycles <= 32'd0;
            debug_phase_renderer_mode <= 2'd0;
        end else begin
            stream_axi_active_q <=
                render_state == RST_STREAM_START ||
                render_state == RST_STREAM_WAIT ||
                render_state == RST_GEOMETRY_START ||
                render_state == RST_GEOMETRY_WAIT;
            geometry_axi_active_q <=
                render_state == RST_GEOMETRY_START ||
                render_state == RST_GEOMETRY_WAIT;
            present_axi_active_q <=
                render_state == RST_PRESENT_START ||
                render_state == RST_PRESENT_WAIT;

            if (render_busy && render_state != RST_DONE) begin
                render_cycle_counter_low <=
                    render_cycle_counter_low + 32'd1;
                if (render_cycle_counter_low == 32'hffff_ffff)
                    render_cycle_counter_high <=
                        render_cycle_counter_high + 32'd1;
            end
            if (render_busy) begin
                if (phase_command_fetch_active) begin
                    debug_phase_command_fetch_cycles <=
                        debug_phase_command_fetch_cycles + 32'd1;
                end
                if (phase_vertex_fetch_active) begin
                    debug_phase_vertex_fetch_cycles <=
                        debug_phase_vertex_fetch_cycles + 32'd1;
                end
                if (phase_primitive_fetch_active) begin
                    debug_phase_primitive_fetch_cycles <=
                        debug_phase_primitive_fetch_cycles + 32'd1;
                end
            end

            case (render_state)
                RST_IDLE: begin
                    cmd_m_axi_arvalid <= 1'b0;
                    cmd_m_axi_rready <= 1'b0;
                    if (start_pending) begin
                        render_busy <= 1'b1;
                        render_cycle_counter_low <= 32'd1;
                        render_cycle_counter_high <= 32'd0;
                        debug_phase_command_fetch_cycles <= 32'd0;
                        debug_phase_vertex_fetch_cycles <= 32'd0;
                        debug_phase_primitive_fetch_cycles <= 32'd0;
                        debug_phase_renderer_mode <= 2'd0;
                        if (command_buffer_mode) begin
                            cmd_ptr <= command_base_addr;
                            cmd_bytes_remaining <= command_size_bytes;
                            cmd_beat0 <= 128'd0;
                            cmd_beat1 <= 128'd0;
                            cmd_beat1_resp <= AXI_RESP_OKAY;
                            cmd_fetch2_validate_error_q <= 1'b0;
                            cmd_type <= 32'd0;
                            cmd_size <= 32'd0;
                            cmd_vertex_addr <= 64'd0;
                            cmd_primitive_addr <= 64'd0;
                            cmd_vertex_count <= 32'd0;
                            cmd_triangle_count <= 32'd0;
                            cmd_dividend <= 32'd0;
                            cmd_div_quotient <= 32'd0;
                            cmd_div_remainder <= 2'd0;
                            cmd_div_count <= 6'd0;
                            cmd_vertex_format <= 32'd0;
                            cmd_index_format <= 32'd0;
                            cmd_index_count <= 32'd0;
                            cmd_texture_descriptor_addr <= 64'd0;
                            cmd_texture_descriptor_count <= 32'd0;
                            cmd_texture_generation <= 32'd0;
                            cmd_texture_valid <= 1'b0;
                            cmd_framebuffer_width <= 16'd0;
                            cmd_framebuffer_height <= 16'd0;
                            cmd_framebuffer_stride <= 32'd0;
                            cmd_framebuffer_valid <= 1'b0;
                            cmd_present_addr <= 64'd0;
                            cmd_present_width <= 16'd0;
                            cmd_present_height <= 16'd0;
                            cmd_present_stride <= 32'd0;
                            cmd_present_valid <= 1'b0;
                            render_state <= RST_CMD_HEADER_AR;
                        end else begin
                            cmd_bytes_remaining <= 32'd0;
                            render_state <= RST_DONE;
                        end
                    end
                end

                RST_CMD_HEADER_AR: begin
                    if (!cmd_m_axi_arvalid) begin
                        cmd_m_axi_araddr <= command_base_addr;
                        cmd_m_axi_arvalid <= 1'b1;
                    end else if (cmd_m_axi_ar_hs) begin
                        cmd_m_axi_arvalid <= 1'b0;
                        cmd_m_axi_rready <= 1'b1;
                        render_state <= RST_CMD_HEADER_R;
                    end
                end

                RST_CMD_HEADER_R: begin
                    if (cmd_m_axi_r_hs) begin
                        cmd_m_axi_rready <= 1'b0;
                        render_state <= RST_CMD_HEADER_COMMIT;
                    end
                end

                RST_CMD_HEADER_COMMIT: begin
                    if (cmd_header_invalid_q) begin
                        render_state <= RST_DONE;
                    end else begin
                        cmd_ptr_add_action <= CMD_PTR_ACTION_HEADER;
                        cmd_bytes_remaining <= cmd_header_size_q - 32'd16;
                        cmd_vertex_addr <= 64'd0;
                        cmd_primitive_addr <= 64'd0;
                        cmd_vertex_count <= 32'd0;
                        cmd_triangle_count <= 32'd0;
                        cmd_dividend <= 32'd0;
                        cmd_div_quotient <= 32'd0;
                        cmd_div_remainder <= 2'd0;
                        cmd_div_count <= 6'd0;
                        cmd_vertex_format <= 32'd0;
                        cmd_index_format <= 32'd0;
                        cmd_index_count <= 32'd0;
                        cmd_texture_descriptor_addr <= 64'd0;
                        cmd_texture_descriptor_count <= 32'd0;
                        cmd_texture_generation <= 32'd0;
                        cmd_texture_valid <= 1'b0;
                        cmd_framebuffer_width <= 16'd0;
                        cmd_framebuffer_height <= 16'd0;
                        cmd_framebuffer_stride <= 32'd0;
                        cmd_framebuffer_valid <= 1'b0;
                        cmd_present_addr <= 64'd0;
                        cmd_present_width <= 16'd0;
                        cmd_present_height <= 16'd0;
                        cmd_present_stride <= 32'd0;
                        cmd_present_valid <= 1'b0;
                        render_state <= RST_CMD_PTR_ADD_WAIT;
                    end
                end

                RST_CMD_FETCH_AR: begin
                    if (cmd_bytes_remaining == 0) begin
                        debug_phase_renderer_mode <= 2'd2;
                        if (!cmd_framebuffer_valid ||
                            !cmd_present_valid) begin
                            render_state <= RST_DONE;
                        end else if (model_geometry_mode) begin
                            stream_launch_vertex_base_addr <= 64'd0;
                            stream_launch_vertex_extended_format <= 1'b1;
                            stream_launch_primitive_base_addr <= 64'd0;
                            stream_launch_vertex_count <= 32'd0;
                            stream_launch_triangle_count <=
                                cmd_triangle_count;
                            stream_launch_geometry_mode <= 1'b1;
                            render_state <= RST_GEOMETRY_START;
                        end else if (FURY_PROFILE == 0 &&
                                    pretransformed_geometry_mode) begin
                            stream_launch_vertex_base_addr <=
                                cmd_vertex_addr;
                            stream_launch_vertex_extended_format <= 1'b0;
                            stream_launch_primitive_base_addr <=
                                cmd_primitive_addr;
                            stream_launch_vertex_count <=
                                cmd_vertex_count;
                            stream_launch_triangle_count <=
                                cmd_triangle_count;
                            stream_launch_geometry_mode <= 1'b0;
                            render_state <= RST_STREAM_START;
                        end else begin
                            render_state <= RST_DONE;
                        end
                    end else if (!cmd_m_axi_arvalid) begin
                        cmd_m_axi_araddr <= cmd_ptr;
                        cmd_m_axi_arvalid <= 1'b1;
                    end else if (cmd_m_axi_ar_hs) begin
                        cmd_m_axi_arvalid <= 1'b0;
                        cmd_m_axi_rready <= 1'b1;
                        render_state <= RST_CMD_FETCH_R;
                    end
                end

                RST_CMD_FETCH_R: begin
                    if (cmd_m_axi_r_hs) begin
                        cmd_m_axi_rready <= 1'b0;
                        cmd_beat0 <= routed_m_axi_rdata;
                        cmd_type <= routed_m_axi_rdata[31:0];
                        cmd_size <= routed_m_axi_rdata[63:32];
                        render_state <= RST_CMD_FETCH_DECIDE;
                    end
                end

                RST_CMD_FETCH_DECIDE: begin
                    if (cmd_fetch_invalid_q) begin
                        render_state <= RST_DONE;
                    end else if (cmd_type == CMD_END) begin
                        render_state <= RST_CMD_ADVANCE;
                    end else if (cmd_fetch_two_beats_q) begin
                        render_state <= RST_CMD_FETCH2_AR;
                    end else begin
                        case (cmd_type)
                            CMD_CLEAR_COLOR: begin
                                render_state <= RST_CMD_ADVANCE;
                            end
                            CMD_FENCE: begin
                                render_state <= RST_CMD_ADVANCE;
                            end
                            default: begin
                                render_state <= RST_DONE;
                            end
                        endcase
                    end
                end

                RST_CMD_FETCH2_AR: begin
                    if (!cmd_m_axi_arvalid) begin
                        cmd_ptr_add_action <= CMD_PTR_ACTION_FETCH2;
                        render_state <= RST_CMD_PTR_ADD_WAIT;
                    end else if (cmd_m_axi_ar_hs) begin
                        cmd_m_axi_arvalid <= 1'b0;
                        cmd_m_axi_rready <= 1'b1;
                        render_state <= RST_CMD_FETCH2_R;
                    end
                end

                RST_CMD_FETCH2_R: begin
                    if (cmd_m_axi_r_hs) begin
                        cmd_m_axi_rready <= 1'b0;
                        cmd_beat1 <= routed_m_axi_rdata;
                        cmd_beat1_resp <= routed_m_axi_rresp;
                        render_state <= RST_CMD_FETCH2_VALIDATE;
                    end
                end

                // Validation is intentionally isolated from the architectural
                // register enables.  The SET_PRESENT_TARGET checks include
                // several compares and one subtract; at 400 MHz that cone
                // must finish before the following commit cycle.
                RST_CMD_FETCH2_VALIDATE: begin
                    cmd_fetch2_validate_error_q <=
                        cmd_fetch2_validate_error_raw;
                    render_state <= RST_CMD_FETCH2_DECIDE;
                end

                RST_CMD_FETCH2_DECIDE: begin
                    if (cmd_fetch2_validate_error_q)
                        render_state <= RST_DONE;
                    else
                        render_state <= RST_CMD_FETCH2_COMMIT;
                    cmd_fetch2_validate_error_q <= 1'b0;
                end

                RST_CMD_FETCH2_COMMIT: begin
                    case (cmd_type)
                        CMD_SET_FRAMEBUFFER: begin
                            cmd_framebuffer_width <= cmd_beat1[15:0];
                            cmd_framebuffer_height <= cmd_beat1[47:32];
                            cmd_framebuffer_stride <= cmd_beat1[95:64];
                            cmd_framebuffer_valid <= 1'b1;
                            render_state <= RST_CMD_ADVANCE;
                        end
                        CMD_SET_PRESENT_TARGET: begin
                            cmd_present_addr <= cmd_beat0[127:64];
                            cmd_present_width <= cmd_beat1[15:0];
                            cmd_present_height <= cmd_beat1[47:32];
                            cmd_present_stride <= cmd_beat1[95:64];
                            cmd_present_valid <= 1'b1;
                            render_state <= RST_CMD_ADVANCE;
                        end
                        CMD_BIND_VERTEX_BUFFER: begin
                            cmd_vertex_addr <= cmd_beat0[127:64];
                            cmd_vertex_count <= cmd_beat1[63:32];
                            cmd_vertex_format <= cmd_beat1[95:64];
                            render_state <= RST_CMD_ADVANCE;
                        end
                        CMD_BIND_INDEX_BUFFER: begin
                            cmd_primitive_addr <= cmd_beat0[127:64];
                            cmd_index_count <= cmd_beat1[31:0];
                            cmd_index_format <= cmd_beat1[63:32];
                            render_state <= RST_CMD_ADVANCE;
                        end
                        CMD_DRAW_INDEXED: begin
                            cmd_dividend <= cmd_beat0[127:96];
                            cmd_div_quotient <= 32'd0;
                            cmd_div_remainder <= 2'd0;
                            cmd_div_count <= 6'd0;
                            render_state <= RST_CMD_ADVANCE;
                        end
                        CMD_BIND_TEXTURE_TABLE: begin
                            cmd_texture_descriptor_addr <= cmd_beat0[127:64];
                            cmd_texture_descriptor_count <= cmd_beat1[31:0];
                            cmd_texture_generation <= cmd_beat1[95:64];
                            cmd_texture_valid <= 1'b1;
                            render_state <= RST_CMD_ADVANCE;
                        end
                        CMD_FENCE: begin
                            render_state <= RST_CMD_ADVANCE;
                        end
                        default: begin
                            render_state <= RST_DONE;
                        end
                    endcase
                end

                // Keep AXI response decode out of the command pointer update
                // cone. cmd_type and cmd_size were captured before this stage.
                RST_CMD_ADVANCE: begin
                    if (cmd_type == CMD_END) begin
                        cmd_bytes_remaining <= 32'd0;
                        if (cmd_type == CMD_DRAW_INDEXED)
                            render_state <= RST_CMD_DRAW_DIV;
                        else
                            render_state <= RST_CMD_FETCH_AR;
                    end else begin
                        cmd_ptr_add_action <= CMD_PTR_ACTION_ADVANCE;
                        cmd_bytes_remaining <=
                            cmd_bytes_remaining - cmd_size;
                        render_state <= RST_CMD_PTR_ADD_WAIT;
                    end
                end

                RST_CMD_PTR_ADD_WAIT: begin
                    if (cmd_ptr_add_valid) begin
                        case (cmd_ptr_add_action)
                            CMD_PTR_ACTION_HEADER: begin
                                cmd_ptr <= cmd_ptr_add_value;
                                render_state <= RST_CMD_FETCH_AR;
                            end
                            CMD_PTR_ACTION_FETCH2: begin
                                cmd_m_axi_araddr <= cmd_ptr_add_value;
                                cmd_m_axi_arvalid <= 1'b1;
                                render_state <= RST_CMD_FETCH2_AR;
                            end
                            default: begin
                                cmd_ptr <= cmd_ptr_add_value;
                                if (cmd_type == CMD_DRAW_INDEXED)
                                    render_state <= RST_CMD_DRAW_DIV;
                                else
                                    render_state <= RST_CMD_FETCH_AR;
                            end
                        endcase
                    end
                end

                RST_CMD_DRAW_DIV: begin
                    cmd_dividend <= {cmd_dividend[30:0], 1'b0};
                    cmd_div_quotient <= cmd_div_next_quotient;
                    cmd_div_remainder <= cmd_div_next_remainder;
                    if (cmd_div_count == 6'd31) begin
                        cmd_triangle_count <= cmd_div_next_quotient;
                        render_state <= RST_CMD_FETCH_AR;
                    end else begin
                        cmd_div_count <= cmd_div_count + 6'd1;
                    end
                end

                RST_STREAM_START: begin
                    render_state <= RST_STREAM_WAIT;
                end

                RST_STREAM_WAIT: begin
                    if (stream_renderer_done) begin
                        if (stream_renderer_error || !cmd_present_valid) begin
                            render_state <= RST_DONE;
                        end else begin
                            render_state <= RST_PRESENT_START;
                        end
                    end
                end

                RST_GEOMETRY_START: begin
                    render_state <= RST_GEOMETRY_WAIT;
                end

                RST_GEOMETRY_WAIT: begin
                    if (stream_renderer_done) begin
                        if (geometry_error || stream_renderer_error ||
                            !cmd_present_valid) begin
                            render_state <= RST_DONE;
                        end else begin
                            render_state <= RST_PRESENT_START;
                        end
                    end
                end

                RST_PRESENT_START: begin
                    render_state <= RST_PRESENT_WAIT;
                end

                RST_PRESENT_WAIT: begin
                    if (present_done) begin
                        render_state <= RST_DONE;
                    end
                end

                RST_DONE: begin
                    render_busy <= 1'b0;
                    render_state <= RST_IDLE;
                end

                default: begin
                    render_state <= RST_IDLE;
                    render_busy <= 1'b0;
                end
            endcase
        end
    end

endmodule
