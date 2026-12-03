// Two registered beats isolate native TX arbitration from hard-IP WAIT.
module taau_pcie_tx_elastic (
    input wire clk,
    input wire reset,
    input wire link_up,
    output reg mux_link_up,
    input wire s_sop,
    input wire s_eop,
    input wire [7:0] s_valid,
    input wire [255:0] s_data,
    output wire s_wait,
    output wire m_sop,
    output wire m_eop,
    output wire [7:0] m_valid,
    output wire [255:0] m_data,
    input wire m_wait
);
    reg [265:0] slot0;
    reg [265:0] slot1;
    reg read_pointer;
    reg write_pointer;
    reg [1:0] used;

    wire full = used == 2;
    wire output_active = !reset && link_up && used != 0;
    wire [265:0] head = read_pointer ? slot1 : slot0;

    // A full queue waits for its next registered occupancy update. A pop
    // never creates a combinational path from m_wait to native arbitration.
    assign s_wait = reset || !link_up || full;
    assign m_sop = output_active && head[265];
    assign m_eop = output_active && head[264];
    assign m_valid = output_active ? head[263:256] : 8'd0;
    assign m_data = head[255:0];

    wire push = (|s_valid) && !s_wait;
    wire pop = (|m_valid) && !m_wait;
    wire storage_available = !full;
    wire [265:0] input_beat = {s_sop, s_eop, s_valid, s_data};
    reg slot0_capture, slot1_capture;

    // Preserve the procedural decode, including its unknown-state behavior.
    always @* begin
        slot0_capture = 0;
        slot1_capture = 0;
        if (storage_available) begin
            if (write_pointer)
                slot1_capture = 1;
            else
                slot0_capture = 1;
        end
    end

    // The write pointer selects a free bank whenever the queue is not full.
    // Capture it speculatively, including during reset or a paused link. Only
    // push publishes its contents, and every push captures that cycle's beat.
    // Local identity buffers distribute each bank enable over at most 64 bits.
    // Reset and external handshake logic stay outside the payload enables.
    genvar group_index;
    generate for (group_index = 0; group_index < 5; group_index = group_index + 1) begin: payload_groups
        localparam integer GROUP_BITS = group_index == 4 ? 10 : 64;
        (* syn_keep=1, syn_dont_touch=1 *) wire slot0_load, slot1_load;
        (* syn_keep=1, syn_dont_touch=1 *) LUT1 #(.INIT(2'h2)) slot0_buffer (
            .I0(slot0_capture), .F(slot0_load));
        (* syn_keep=1, syn_dont_touch=1 *) LUT1 #(.INIT(2'h2)) slot1_buffer (
            .I0(slot1_capture), .F(slot1_load));
        always @(posedge clk) begin
            if (slot0_load)
                slot0[group_index*64 +: GROUP_BITS] <= input_beat[group_index*64 +: GROUP_BITS];
            if (slot1_load)
                slot1[group_index*64 +: GROUP_BITS] <= input_beat[group_index*64 +: GROUP_BITS];
        end
    end endgenerate

    always @(posedge clk) begin
        if (reset) begin
            mux_link_up <= 0;
            read_pointer <= 0;
            write_pointer <= 0;
            used <= 0;
        end else begin
            // Vendor priming and private owners must share the reset epoch.
            // Physical link loss pauses this queue without re-priming the mux.
            if (link_up)
                mux_link_up <= 1;
            if (push) begin
                write_pointer <= !write_pointer;
            end
            if (pop)
                read_pointer <= !read_pointer;
            case ({push, pop})
                2'b10: used <= used + 1'b1;
                2'b01: used <= used - 1'b1;
                default: used <= used;
            endcase
        end
    end
endmodule
