module axi_lite_status_regs #(
    parameter integer ADDR_WIDTH = 32,
    parameter integer DATA_WIDTH = 32,
    parameter integer RECOVERY_TIMEOUT_CYCLES = 250000000
) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 S_AXI_ACLK CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF S_AXI, ASSOCIATED_RESET s_axi_aresetn, FREQ_HZ 250000000" *)
    input wire s_axi_aclk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 S_AXI_ARESETN RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input wire s_axi_aresetn,

    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 STATUS_DDR_CLK CLK" *)
    (* X_INTERFACE_PARAMETER = "FREQ_HZ 333250000" *)
    input wire status_ddr_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 STATUS_GPU_CLK CLK" *)
    input wire status_gpu_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 STATUS_TMU_CLK CLK" *)
    input wire status_tmu_clk,

    (* X_INTERFACE_IGNORE = "true" *) input wire status_user_lnk_up,
    (* X_INTERFACE_IGNORE = "true" *) input wire status_ddr_calib_done,
    (* X_INTERFACE_IGNORE = "true" *) input wire status_xdma_aresetn,
    (* X_INTERFACE_IGNORE = "true" *) input wire status_gpu_clk_locked,
    (* X_INTERFACE_IGNORE = "true" *) input wire status_gpu_resetn,
    (* X_INTERFACE_IGNORE = "true" *) input wire status_tmu_resetn,
    (* X_INTERFACE_IGNORE = "true" *) input wire recovery_drained,
    (* X_INTERFACE_IGNORE = "true" *) input wire recovery_fault,
    (* X_INTERFACE_IGNORE = "true" *) output wire recovery_isolate,
    (* X_INTERFACE_IGNORE = "true" *) output wire recovery_reset_hold,
    (* X_INTERFACE_IGNORE = "true" *) input wire status_ddr_ui_reset,
    (* X_INTERFACE_IGNORE = "true" *) input wire [511:0] status_xdma_axi,
    (* X_INTERFACE_IGNORE = "true" *) input wire [511:0] status_ddr_axi,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWADDR" *)
    input wire [ADDR_WIDTH-1:0] s_axi_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWPROT" *)
    input wire [2:0] s_axi_awprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWVALID" *)
    input wire s_axi_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWREADY" *)
    output wire s_axi_awready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WDATA" *)
    input wire [DATA_WIDTH-1:0] s_axi_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WSTRB" *)
    input wire [(DATA_WIDTH/8)-1:0] s_axi_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WVALID" *)
    input wire s_axi_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WREADY" *)
    output wire s_axi_wready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BRESP" *)
    output wire [1:0] s_axi_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BVALID" *)
    output reg s_axi_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BREADY" *)
    input wire s_axi_bready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARADDR" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME S_AXI, DATA_WIDTH 32, PROTOCOL AXI4LITE, FREQ_HZ 250000000, ID_WIDTH 0, ADDR_WIDTH 32, HAS_BURST 0, HAS_LOCK 0, HAS_PROT 1, HAS_CACHE 0, HAS_QOS 0, HAS_REGION 0, HAS_WSTRB 1, HAS_BRESP 1, HAS_RRESP 1, SUPPORTS_NARROW_BURST 0, NUM_READ_OUTSTANDING 1, NUM_WRITE_OUTSTANDING 1, READ_WRITE_MODE READ_WRITE" *)
    input wire [ADDR_WIDTH-1:0] s_axi_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARPROT" *)
    input wire [2:0] s_axi_arprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARVALID" *)
    input wire s_axi_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARREADY" *)
    output wire s_axi_arready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RDATA" *)
    output reg [DATA_WIDTH-1:0] s_axi_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RRESP" *)
    output wire [1:0] s_axi_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RVALID" *)
    output reg s_axi_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RREADY" *)
    input wire s_axi_rready
);

    localparam [31:0] DIAG_MAGIC = 32'h4750_4435; // "GPD5"
    localparam [31:0] DIAG_VERSION = 32'h0002_0001;
    localparam [31:0] RECOVERY_MAGIC = 32'h4752_4331; // "GRC1"

    wire user_lnk_up_sync = status_user_lnk_up;
    wire ddr_calib_done_sync;
    wire xdma_aresetn_sync = status_xdma_aresetn;
    wire gpu_clk_locked_sync;
    wire gpu_resetn_sync;
    wire tmu_resetn_sync;
    wire recovery_drained_sync;
    wire recovery_fault_sync;
    wire recovery_isolate_control;
    wire [31:0] recovery_status;
    wire [31:0] recovery_generation;
    wire [31:0] recovery_failure;
    wire [31:0] recovery_elapsed;
    wire ddr_ui_reset_sync;
    wire [511:0] ddr_axi_stats_sync;

    reg aw_seen;
    reg w_seen;
    reg [ADDR_WIDTH-1:0] awaddr_reg;
    reg [DATA_WIDTH-1:0] wdata_reg;
    reg [(DATA_WIDTH/8)-1:0] wstrb_reg;
    reg [31:0] scratch_reg;
    reg [31:0] read_count;
    reg [31:0] write_count;
    reg [31:0] cycle_count;

    wire write_complete = aw_seen && w_seen && !s_axi_bvalid;
    wire recovery_request = write_complete && awaddr_reg[7:2] == 6'h29 &&
                            wstrb_reg[0] && wdata_reg[0];
    wire [31:0] status_word = {
        25'b0,
        ddr_ui_reset_sync,
        gpu_resetn_sync,
        gpu_clk_locked_sync,
        xdma_aresetn_sync,
        ddr_calib_done_sync,
        user_lnk_up_sync
    };

    assign s_axi_awready = s_axi_aresetn && !aw_seen && !s_axi_bvalid;
    assign s_axi_wready = s_axi_aresetn && !w_seen && !s_axi_bvalid;
    assign s_axi_bresp = 2'b00;
    assign s_axi_arready = s_axi_aresetn && !s_axi_rvalid;
    assign s_axi_rresp = 2'b00;

    wire unused_inputs = ^{
        s_axi_awprot,
        s_axi_arprot
    };

    function [31:0] apply_wstrb;
        input [31:0] old_value;
        input [31:0] new_value;
        input [3:0] strb;
        integer i;
        begin
            apply_wstrb = old_value;
            for (i = 0; i < 4; i = i + 1) begin
                if (strb[i]) begin
                    apply_wstrb[(i*8) +: 8] = new_value[(i*8) +: 8];
                end
            end
        end
    endfunction

    function [31:0] read_reg;
        input [ADDR_WIDTH-1:0] addr;
        reg [5:0] word_addr;
        begin
            word_addr = addr[7:2];
            case (word_addr)
                6'h00: read_reg = DIAG_MAGIC;
                6'h01: read_reg = DIAG_VERSION;
                6'h02: read_reg = status_word;
                6'h03: read_reg = {26'b0, status_word[5:0]};
                6'h04: read_reg = read_count;
                6'h05: read_reg = write_count;
                6'h06: read_reg = scratch_reg;
                6'h07: read_reg = cycle_count;
                6'h28: read_reg = RECOVERY_MAGIC;
                6'h29: read_reg = 32'd0; // request is a write-one pulse
                6'h2a: read_reg = recovery_status;
                6'h2b: read_reg = recovery_generation;
                6'h2c: read_reg = recovery_failure;
                6'h2d: read_reg = recovery_elapsed;
                default: begin
                    if ((word_addr >= 6'h08) && (word_addr <= 6'h17)) begin
                        read_reg = status_xdma_axi[(word_addr - 6'h08) * 32 +: 32];
                    end else if ((word_addr >= 6'h18) && (word_addr <= 6'h27)) begin
                        read_reg = ddr_axi_stats_sync[(word_addr - 6'h18) * 32 +: 32];
                    end else begin
                        read_reg = 32'h0000_0000;
                    end
                end
            endcase
        end
    endfunction

    // The sequencer and these registers survive a GPU/TMU soft reset. DDR,
    // the AXI drain bridge and XDMA must retain their base reset domains.
    mygpu_recovery_controller #(
        .TIMEOUT_CYCLES(RECOVERY_TIMEOUT_CYCLES)
    ) recovery_controller (
        .clk(s_axi_aclk), .resetn(s_axi_aresetn),
        .request(recovery_request), .drained(recovery_drained_sync),
        .fault(recovery_fault_sync), .gpu_resetn(gpu_resetn_sync),
        .tmu_resetn(tmu_resetn_sync), .isolate(recovery_isolate_control),
        .reset_hold(recovery_reset_hold), .status(recovery_status),
        .generation(recovery_generation), .failure_reason(recovery_failure),
        .elapsed(recovery_elapsed)
    );

    xpm_cdc_single #(.DEST_SYNC_FF(2), .INIT_SYNC_FF(0),
        .SIM_ASSERT_CHK(0), .SRC_INPUT_REG(0)) recovery_isolate_cdc (
        .src_clk(s_axi_aclk), .src_in(recovery_isolate_control),
        .dest_clk(status_gpu_clk), .dest_out(recovery_isolate)
    );
    // Register the counter-derived acknowledgement before crossing domains;
    // a combinational zero-detect glitch must never authorize a soft reset.
    xpm_cdc_single #(.DEST_SYNC_FF(2), .INIT_SYNC_FF(0),
        .SIM_ASSERT_CHK(0), .SRC_INPUT_REG(1)) recovery_drained_cdc (
        .src_clk(status_gpu_clk), .src_in(recovery_drained),
        .dest_clk(s_axi_aclk), .dest_out(recovery_drained_sync)
    );
    xpm_cdc_single #(.DEST_SYNC_FF(2), .INIT_SYNC_FF(0),
        .SIM_ASSERT_CHK(0), .SRC_INPUT_REG(0)) recovery_fault_cdc (
        .src_clk(status_gpu_clk), .src_in(recovery_fault),
        .dest_clk(s_axi_aclk), .dest_out(recovery_fault_sync)
    );
    xpm_cdc_single #(.DEST_SYNC_FF(2), .INIT_SYNC_FF(0),
        .SIM_ASSERT_CHK(0), .SRC_INPUT_REG(0)) tmu_resetn_cdc (
        .src_clk(status_tmu_clk), .src_in(status_tmu_resetn),
        .dest_clk(s_axi_aclk), .dest_out(tmu_resetn_sync)
    );

    xpm_cdc_array_single #(
        .DEST_SYNC_FF(2),
        .INIT_SYNC_FF(0),
        .SIM_ASSERT_CHK(0),
        .SRC_INPUT_REG(0),
        .WIDTH(512)
    ) ddr_axi_stats_cdc (
        .src_clk(status_ddr_clk),
        .src_in(status_ddr_axi),
        .dest_clk(s_axi_aclk),
        .dest_out(ddr_axi_stats_sync)
    );

    xpm_cdc_single #(
        .DEST_SYNC_FF(2),
        .INIT_SYNC_FF(0),
        .SIM_ASSERT_CHK(0),
        .SRC_INPUT_REG(0)
    ) ddr_calib_done_cdc (
        .src_clk(status_ddr_clk),
        .src_in(status_ddr_calib_done),
        .dest_clk(s_axi_aclk),
        .dest_out(ddr_calib_done_sync)
    );

    xpm_cdc_single #(
        .DEST_SYNC_FF(2),
        .INIT_SYNC_FF(0),
        .SIM_ASSERT_CHK(0),
        .SRC_INPUT_REG(0)
    ) gpu_clk_locked_cdc (
        .src_clk(status_gpu_clk),
        .src_in(status_gpu_clk_locked),
        .dest_clk(s_axi_aclk),
        .dest_out(gpu_clk_locked_sync)
    );

    xpm_cdc_single #(
        .DEST_SYNC_FF(2),
        .INIT_SYNC_FF(0),
        .SIM_ASSERT_CHK(0),
        .SRC_INPUT_REG(0)
    ) gpu_resetn_cdc (
        .src_clk(status_gpu_clk),
        .src_in(status_gpu_resetn),
        .dest_clk(s_axi_aclk),
        .dest_out(gpu_resetn_sync)
    );

    xpm_cdc_single #(
        .DEST_SYNC_FF(2),
        .INIT_SYNC_FF(0),
        .SIM_ASSERT_CHK(0),
        .SRC_INPUT_REG(0)
    ) ddr_ui_reset_cdc (
        .src_clk(status_ddr_clk),
        .src_in(status_ddr_ui_reset),
        .dest_clk(s_axi_aclk),
        .dest_out(ddr_ui_reset_sync)
    );

    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            aw_seen <= 1'b0;
            w_seen <= 1'b0;
            awaddr_reg <= {ADDR_WIDTH{1'b0}};
            wdata_reg <= {DATA_WIDTH{1'b0}};
            wstrb_reg <= {(DATA_WIDTH/8){1'b0}};
            scratch_reg <= 32'h0000_0000;
            read_count <= 32'h0000_0000;
            write_count <= 32'h0000_0000;
            cycle_count <= 32'h0000_0000;
            s_axi_bvalid <= 1'b0;
            s_axi_rdata <= {DATA_WIDTH{1'b0}};
            s_axi_rvalid <= 1'b0;
        end else begin
            cycle_count <= cycle_count + 1'b1;

            if (s_axi_awvalid && s_axi_awready) begin
                aw_seen <= 1'b1;
                awaddr_reg <= s_axi_awaddr;
            end

            if (s_axi_wvalid && s_axi_wready) begin
                w_seen <= 1'b1;
                wdata_reg <= s_axi_wdata;
                wstrb_reg <= s_axi_wstrb;
            end

            if (write_complete) begin
                write_count <= write_count + 1'b1;
                if (awaddr_reg[7:2] == 6'h06) begin
                    scratch_reg <= apply_wstrb(scratch_reg, wdata_reg[31:0], wstrb_reg[3:0]);
                end
                s_axi_bvalid <= 1'b1;
                aw_seen <= 1'b0;
                w_seen <= 1'b0;
            end else if (s_axi_bvalid && s_axi_bready) begin
                s_axi_bvalid <= 1'b0;
            end

            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rdata <= read_reg(s_axi_araddr);
                s_axi_rvalid <= 1'b1;
                read_count <= read_count + 1'b1;
            end else if (s_axi_rvalid && s_axi_rready) begin
                s_axi_rvalid <= 1'b0;
            end
        end
    end

endmodule
