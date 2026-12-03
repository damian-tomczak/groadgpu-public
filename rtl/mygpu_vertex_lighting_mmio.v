`timescale 1ns / 1ps

// LIT1 on the GPU side of the existing AXI control CDC. BEGIN, operands and
// SUBMIT use the same ordered write FIFO. Reads can travel independently;
// software waits for its exact completion token, never just for "idle".
module mygpu_vertex_lighting_mmio (
    input  wire         clk,
    input  wire         resetn,
    input  wire         write_valid,
    input  wire [11:0]  write_offset,
    input  wire [127:0] write_data,
    input  wire [15:0]  write_strobe,
    output wire [127:0] readback
);
    localparam [31:0] MAGIC = 32'h4c49_5431;
    wire begin_request = write_valid && write_offset[11:4] == 8'h18 &&
                         write_strobe == 16'h000f;
    wire submit = write_valid && write_offset[11:4] == 8'h19 &&
                  write_strobe == 16'h000f;
    wire operand = write_valid && write_offset[11:10] == 2'b10 &&
                   write_offset[9:4] < 6'd56;
    // AXI upsizing can align AWADDR down to the 128-bit beat. WSTRB
    // identifies the actual dword for the driver's aligned iowrite32.
    reg [1:0] lane;
    reg full_dword;
    always @* begin
        full_dword = 1'b1;
        case (write_strobe)
            16'h000f: lane = 0;
            16'h00f0: lane = 1;
            16'h0f00: lane = 2;
            16'hf000: lane = 3;
            default: begin lane = 0; full_dword = 1'b0; end
        endcase
    end

    reg [31:0] token, completed, result;
    reg [7:0] word_count;
    reg loading, running, bad_packet, completed_error;

    // Register each engine input, including its local abort, so BEGIN can
    // cancel a timed-out request without a combinational MMIO reset tree.
    reg engine_resetn, cfg_we, start;
    reg [7:0] cfg_addr;
    reg [31:0] cfg_wdata;
    wire engine_done;
    wire [31:0] color;
    mygpu_vertex_lighting engine (
        .clk(clk), .resetn(engine_resetn), .cfg_we(cfg_we), .cfg_addr(cfg_addr),
        .cfg_wdata(cfg_wdata), .start(start), .busy(), .done(engine_done), .color(color)
    );

    wire valid_submission = !bad_packet && word_count != 0 &&
                            write_data[31:0] == {24'd0, word_count};
    // Status echoes the most recently accepted token, even while the engine
    // is busy. A freshly rebound driver can therefore avoid reusing it.
    assign readback = {completed_error, token[30:0], result, completed, MAGIC};

    always @(posedge clk) begin
        engine_resetn <= resetn && !begin_request;
        cfg_we <= resetn && loading && operand && full_dword;
        cfg_addr <= {write_offset[9:4], lane};
        cfg_wdata <= write_data[lane*32 +: 32];
        start <= resetn && loading && submit && valid_submission;
        if (!resetn) begin
            token <= 0;
            completed <= 0;
            result <= 0;
            completed_error <= 0;
            loading <= 0;
            running <= 0;
            word_count <= 0;
            bad_packet <= 0;
        end else if (begin_request) begin
            // Zero is an explicit, idempotent cancel. No engine DMA or
            // host buffer survives cancellation.
            token <= write_data[31:0];
            completed <= 0;
            result <= 0;
            completed_error <= 0;
            loading <= |write_data[31:0];
            running <= 0;
            word_count <= 0;
            bad_packet <= 0;
        end else if (loading && operand) begin
            if (full_dword && word_count < 8'd224)
                word_count <= word_count + 1'b1;
            else
                bad_packet <= 1'b1;
        end else if (loading && submit) begin
            loading <= 1'b0;
            running <= valid_submission;
            if (!valid_submission) begin
                completed <= token;
                completed_error <= 1'b1;
            end
        end else if (running && engine_done) begin
            completed <= token;
            result <= color;
            running <= 1'b0;
        end
    end
endmodule
