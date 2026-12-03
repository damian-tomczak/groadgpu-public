`timescale 1ns / 1ps

module mygpu_texture_l1_store #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 128,
    parameter integer SET_INDEX_WIDTH = 10,
    parameter integer TOKEN_WIDTH = 2
) (
    input wire clk,
    input wire resetn,
    input wire flush,

    output wire ready,

    input wire lookup_valid,
    input wire [ADDR_WIDTH-1:0] lookup_addr,
    input wire [TOKEN_WIDTH-1:0] lookup_token,

    output wire lookup_rsp_valid,
    output wire lookup_rsp_hit,
    output wire [DATA_WIDTH-1:0] lookup_rsp_data,
    output wire [DATA_WIDTH-1:0] lookup_decode_data,
    output wire [TOKEN_WIDTH-1:0] lookup_rsp_token,
    output wire [ADDR_WIDTH-1:0] lookup_rsp_line_addr,
    output wire [SET_INDEX_WIDTH-1:0] lookup_rsp_set,
    output wire [ADDR_WIDTH-SET_INDEX_WIDTH-5:0] lookup_rsp_tag,
    output wire [1:0] lookup_rsp_beat,
    output wire [1:0] lookup_rsp_word,
    output wire [1:0] lookup_rsp_byte,
    output wire [1:0] lookup_rsp_way,
    output wire [1:0] lookup_rsp_fill_way,

    input wire reserve_valid,
    input wire [SET_INDEX_WIDTH-1:0] reserve_set,
    input wire [1:0] reserve_way,

    input wire fill_write_valid,
    input wire [SET_INDEX_WIDTH-1:0] fill_write_set,
    input wire [1:0] fill_write_way,
    input wire [1:0] fill_write_beat,
    input wire [DATA_WIDTH-1:0] fill_write_data,

    input wire fill_commit_valid,
    input wire [SET_INDEX_WIDTH-1:0] fill_commit_set,
    input wire [1:0] fill_commit_way,
    input wire [ADDR_WIDTH-SET_INDEX_WIDTH-5:0] fill_commit_tag,

    input wire fill_abort_valid,
    input wire [SET_INDEX_WIDTH-1:0] fill_abort_set,
    input wire [1:0] fill_abort_way,

    output wire [31:0] lookup_decode_word
);

    localparam integer LINE_OFFSET_BITS = 4;
    localparam integer TAG_WIDTH =
        ADDR_WIDTH - SET_INDEX_WIDTH - LINE_OFFSET_BITS;
    localparam integer SET_COUNT = 1 << SET_INDEX_WIDTH;
    localparam integer METADATA_WIDTH = TAG_WIDTH + 2;
    localparam integer DATA_BANK_WIDTH = DATA_WIDTH / 2;

    // Accept lookup commands into a local register before they reach the four
    // metadata BRAM enables.  The cache scheduler may be placed beside the
    // backend state RAMs, while the tag BRAMs follow the packed L1 data URAMs;
    // this boundary keeps that distance out of the 480 MHz memory enable path.
    reg lookup_input_valid;
    reg [ADDR_WIDTH-1:0] lookup_input_addr;
    reg [TOKEN_WIDTH-1:0] lookup_input_token;
    wire [SET_INDEX_WIDTH-1:0] request_set = lookup_input_addr[
        LINE_OFFSET_BITS + SET_INDEX_WIDTH - 1:LINE_OFFSET_BITS];
    wire [TAG_WIDTH-1:0] request_tag = lookup_input_addr[
        ADDR_WIDTH-1:LINE_OFFSET_BITS + SET_INDEX_WIDTH];

    // Packing tag, valid and reservation into one word per way avoids the
    // large decoded flip-flop arrays that otherwise dominate the L1.
    // Port A is the pipelined lookup; port B updates one metadata entry.
    (* ram_style = "block" *) reg [METADATA_WIDTH-1:0]
        metadata_way0 [0:SET_COUNT-1];
    (* ram_style = "block" *) reg [METADATA_WIDTH-1:0]
        metadata_way1 [0:SET_COUNT-1];
    (* ram_style = "block" *) reg [METADATA_WIDTH-1:0]
        metadata_way2 [0:SET_COUNT-1];
    (* ram_style = "block" *) reg [METADATA_WIDTH-1:0]
        metadata_way3 [0:SET_COUNT-1];
    reg clear_active;
    reg [SET_INDEX_WIDTH-1:0] clear_set;
    reg [1:0] replacement_way;
    reg metadata_write_enable0;
    reg metadata_write_enable1;
    reg metadata_write_enable2;
    reg metadata_write_enable3;
    reg [SET_INDEX_WIDTH-1:0] metadata_write_addr0;
    reg [SET_INDEX_WIDTH-1:0] metadata_write_addr1;
    reg [SET_INDEX_WIDTH-1:0] metadata_write_addr2;
    reg [SET_INDEX_WIDTH-1:0] metadata_write_addr3;
    reg [METADATA_WIDTH-1:0] metadata_write_data0;
    reg [METADATA_WIDTH-1:0] metadata_write_data1;
    reg [METADATA_WIDTH-1:0] metadata_write_data2;
    reg [METADATA_WIDTH-1:0] metadata_write_data3;
    reg metadata_write_enable0_q;
    reg metadata_write_enable1_q;
    reg metadata_write_enable2_q;
    reg metadata_write_enable3_q;
    reg [SET_INDEX_WIDTH-1:0] metadata_write_addr0_q;
    reg [SET_INDEX_WIDTH-1:0] metadata_write_addr1_q;
    reg [SET_INDEX_WIDTH-1:0] metadata_write_addr2_q;
    reg [SET_INDEX_WIDTH-1:0] metadata_write_addr3_q;
    reg [METADATA_WIDTH-1:0] metadata_write_data0_q;
    reg [METADATA_WIDTH-1:0] metadata_write_data1_q;
    reg [METADATA_WIDTH-1:0] metadata_write_data2_q;
    reg [METADATA_WIDTH-1:0] metadata_write_data3_q;
    reg metadata_clear_pending;

    // The four ways share one logical 4096x128 data store, physically split
    // into two 4096x64 banks. Each bank fits one URAM and receives a dedicated
    // address register, allowing placement to keep that launch register beside
    // its URAM instead of stretching one fanout-two address bus across both.
    (* ram_style = "ultra" *) reg [DATA_BANK_WIDTH-1:0]
        cache_data_lo [0:SET_COUNT*4-1];
    (* ram_style = "ultra" *) reg [DATA_BANK_WIDTH-1:0]
        cache_data_hi [0:SET_COUNT*4-1];

    reg stage1_valid;
    reg [TOKEN_WIDTH-1:0] stage1_token;
    reg [ADDR_WIDTH-1:0] stage1_line_addr;
    reg [SET_INDEX_WIDTH-1:0] stage1_set;
    reg [TAG_WIDTH-1:0] stage1_tag;
    reg [1:0] stage1_beat;
    reg [1:0] stage1_word;
    reg [1:0] stage1_byte;
    reg [METADATA_WIDTH-1:0] stage1_metadata0;
    reg [METADATA_WIDTH-1:0] stage1_metadata1;
    reg [METADATA_WIDTH-1:0] stage1_metadata2;
    reg [METADATA_WIDTH-1:0] stage1_metadata3;
    reg [1:0] stage1_victim;
    // Capture the BRAM metadata outputs before tag comparison. This keeps the
    // synchronous lookup accepting one request per cycle while preventing the
    // BRAM clock-to-out, four tag comparators and URAM read enable from sharing
    // one 480 MHz timing path.
    reg tag_stage_valid;
    reg [TOKEN_WIDTH-1:0] tag_stage_token;
    reg [ADDR_WIDTH-1:0] tag_stage_line_addr;
    reg [SET_INDEX_WIDTH-1:0] tag_stage_set;
    reg [TAG_WIDTH-1:0] tag_stage_tag;
    (* KEEP = "TRUE", max_fanout = 1 *)
    reg [TAG_WIDTH-1:0] tag_compare0_q;
    (* KEEP = "TRUE", max_fanout = 1 *)
    reg [TAG_WIDTH-1:0] tag_compare1_q;
    (* KEEP = "TRUE", max_fanout = 1 *)
    reg [TAG_WIDTH-1:0] tag_compare2_q;
    (* KEEP = "TRUE", max_fanout = 1 *)
    reg [TAG_WIDTH-1:0] tag_compare3_q;
    reg [1:0] tag_stage_beat;
    reg [1:0] tag_stage_word;
    reg [1:0] tag_stage_byte;
    // Keep the synthesis boundary without freezing its placement. Vivado may
    // still replicate or move these payload registers during physical
    // optimization to relieve routing around the four cache ways.
    (* KEEP = "TRUE" *) reg [METADATA_WIDTH-1:0]
        tag_stage_metadata0;
    (* KEEP = "TRUE" *) reg [METADATA_WIDTH-1:0]
        tag_stage_metadata1;
    (* KEEP = "TRUE" *) reg [METADATA_WIDTH-1:0]
        tag_stage_metadata2;
    (* KEEP = "TRUE" *) reg [METADATA_WIDTH-1:0]
        tag_stage_metadata3;
    reg [1:0] tag_stage_victim;
    reg tag_stage_replay;
    reg [DATA_WIDTH-1:0] tag_stage_replay_data;
    reg [1:0] tag_stage_replay_way;

    wire [TAG_WIDTH-1:0] tag_stage_tag0 =
        tag_stage_metadata0[TAG_WIDTH-1:0];
    wire [TAG_WIDTH-1:0] tag_stage_tag1 =
        tag_stage_metadata1[TAG_WIDTH-1:0];
    wire [TAG_WIDTH-1:0] tag_stage_tag2 =
        tag_stage_metadata2[TAG_WIDTH-1:0];
    wire [TAG_WIDTH-1:0] tag_stage_tag3 =
        tag_stage_metadata3[TAG_WIDTH-1:0];
    wire [3:0] tag_stage_way_valid = {
        tag_stage_metadata3[TAG_WIDTH+1],
        tag_stage_metadata2[TAG_WIDTH+1],
        tag_stage_metadata1[TAG_WIDTH+1],
        tag_stage_metadata0[TAG_WIDTH+1]
    };
    wire [3:0] tag_stage_way_reserved = {
        tag_stage_metadata3[TAG_WIDTH],
        tag_stage_metadata2[TAG_WIDTH],
        tag_stage_metadata1[TAG_WIDTH],
        tag_stage_metadata0[TAG_WIDTH]
    };
    wire [3:0] tag_stage_hit_mask = {
        tag_stage_way_valid[3] && tag_stage_tag3 == tag_compare3_q,
        tag_stage_way_valid[2] && tag_stage_tag2 == tag_compare2_q,
        tag_stage_way_valid[1] && tag_stage_tag1 == tag_compare1_q,
        tag_stage_way_valid[0] && tag_stage_tag0 == tag_compare0_q
    };
    // Terminate the four tag comparators before priority selection. A lookup
    // still enters every clock, but the carry-chain equality result no longer
    // shares a 480 MHz cycle with way selection and the packed-URAM address.
    reg match_stage_valid;
    reg [TOKEN_WIDTH-1:0] match_stage_token;
    reg [ADDR_WIDTH-1:0] match_stage_line_addr;
    reg [SET_INDEX_WIDTH-1:0] match_stage_set;
    reg [TAG_WIDTH-1:0] match_stage_tag;
    reg [1:0] match_stage_beat;
    reg [1:0] match_stage_word;
    reg [1:0] match_stage_byte;
    (* KEEP = "TRUE" *) reg [3:0] match_stage_hit_mask;
    reg [3:0] match_stage_way_valid;
    reg [3:0] match_stage_way_reserved;
    reg [1:0] match_stage_victim;
    reg match_stage_replay;
    reg [DATA_WIDTH-1:0] match_stage_replay_data;
    reg [1:0] match_stage_replay_way;
    wire match_stage_hit = |match_stage_hit_mask;
    wire [1:0] match_stage_hit_way = match_stage_hit_mask[0] ? 2'd0 :
        match_stage_hit_mask[1] ? 2'd1 :
        match_stage_hit_mask[2] ? 2'd2 : 2'd3;
    wire [1:0] match_stage_selected_way = match_stage_replay ?
        match_stage_replay_way : match_stage_hit_way;
    wire [3:0] match_stage_invalid_available =
        ~match_stage_way_valid & ~match_stage_way_reserved;
    wire [3:0] match_stage_available = ~match_stage_way_reserved;
    reg [1:0] match_stage_fill_way;
    // The registered tag result addresses the packed data store. Successive
    // tag results can still issue successive URAM reads.
    reg stage2_valid;
    reg stage2_hit;
    reg [TOKEN_WIDTH-1:0] stage2_token;
    reg [ADDR_WIDTH-1:0] stage2_line_addr;
    reg [SET_INDEX_WIDTH-1:0] stage2_set;
    reg [TAG_WIDTH-1:0] stage2_tag;
    reg [1:0] stage2_beat;
    reg [1:0] stage2_word;
    reg [1:0] stage2_byte;
    reg [1:0] stage2_way;
    // Preserve two equivalent address copies so each one can be placed beside
    // its 64-bit URAM bank. KEEP prevents synthesis from merging them back into
    // the fanout-two register that dominated the placed 480 MHz path.
    (* KEEP = "TRUE", max_fanout = 1 *)
    reg [SET_INDEX_WIDTH+1:0] stage2_data_addr_lo;
    (* KEEP = "TRUE", max_fanout = 1 *)
    reg [SET_INDEX_WIDTH+1:0] stage2_data_addr_hi;
    reg [1:0] stage2_fill_way;
    reg stage2_replay;
    reg [DATA_WIDTH-1:0] stage2_replay_data;

    // The registered tag result first captures the selected set/way, then
    // addresses UltraRAM in the following stage. This prevents the replay
    // compare and way-select mux from feeding the URAM address port in one
    // 480 MHz cycle. The response register remains the inferred synchronous
    // memory output, so throughput stays at one lookup per clock.
    (* KEEP = "TRUE" *) reg stage3_valid;
    reg stage3_hit;
    reg [TOKEN_WIDTH-1:0] stage3_token;
    reg [ADDR_WIDTH-1:0] stage3_line_addr;
    reg [SET_INDEX_WIDTH-1:0] stage3_set;
    reg [TAG_WIDTH-1:0] stage3_tag;
    reg [1:0] stage3_beat;
    reg [1:0] stage3_word;
    reg [1:0] stage3_byte;
    reg [1:0] stage3_way;
    reg [1:0] stage3_fill_way;
    reg stage3_replay;
    reg [DATA_WIDTH-1:0] stage3_replay_data;
    reg [DATA_BANK_WIDTH-1:0] stage3_data_lo;
    reg [DATA_BANK_WIDTH-1:0] stage3_data_hi;

    // Isolate the URAM output from the replay mux and the parent decode
    // register.  The packed data store keeps accepting one address per cycle;
    // this response boundary only adds one cycle of lookup latency.
    reg response_valid;
    reg response_hit;
    reg [TOKEN_WIDTH-1:0] response_token;
    reg [ADDR_WIDTH-1:0] response_line_addr;
    reg [SET_INDEX_WIDTH-1:0] response_set;
    reg [TAG_WIDTH-1:0] response_tag;
    reg [1:0] response_beat;
    reg [1:0] response_word;
    reg [1:0] response_byte;
    reg [1:0] response_way;
    reg [1:0] response_fill_way;
    reg response_replay;
    reg [DATA_WIDTH-1:0] response_replay_data;
    // Keep the two data stages in the RAM process below, with no payload
    // clock enables or KEEP barrier. This lets synthesis absorb the second
    // stage into the UltraRAM output pipeline rather than forcing a fabric
    // register on the direct 480 MHz URAM DOUT path. Response validity and
    // replay selection still determine whether these bits are observable.
    reg [DATA_BANK_WIDTH-1:0] response_cache_data_lo;
    reg [DATA_BANK_WIDTH-1:0] response_cache_data_hi;
    // Capture URAM DOUT directly. Fast hits and in-flight last-line replays
    // travel through a parallel register so their mux follows the URAM
    // capture edge. Both data sources and the selector hold across bubbles.
    reg [DATA_WIDTH-1:0] decode_cache_data_q;
    reg [DATA_WIDTH-1:0] decode_forward_data_q;
    reg decode_forward_q;

    // Register the fill command at the L1 boundary. The miss engine can be
    // physically distant from each URAM bank; directly driving BWE/address/data
    // from it was the worst 480 MHz TMU path in the routed Fury design.
    reg fill_write_valid_q;
    reg [SET_INDEX_WIDTH-1:0] fill_write_set_q;
    reg [1:0] fill_write_way_q;
    reg [DATA_WIDTH-1:0] fill_write_data_q;

    reg last_line_valid;
    reg [ADDR_WIDTH-LINE_OFFSET_BITS-1:0] last_line_addr;
    reg [DATA_WIDTH-1:0] last_line_data;
    reg [1:0] last_line_way;
    reg last_line_update_valid_q;
    reg [ADDR_WIDTH-LINE_OFFSET_BITS-1:0] last_line_update_addr_q;
    reg [1:0] last_line_update_way_q;
    wire last_line_capture = response_valid && response_hit &&
        !response_replay && !reserve_valid;

    // Slow requests occupy seven accepting-to-response register boundaries.
    // A last-line response may use the next accepting edge only while that
    // ordered path is empty. It cannot pass an older ordinary request.
    // The six older stages advance every clock. Register their next occupancy
    // using only upstream valid bits, then include the current input stage.
    // This keeps the line-address comparison out of the occupancy register.
    reg ordinary_tail_busy_q;
    wire ordinary_busy = lookup_input_valid || ordinary_tail_busy_q;
    reg fast_response_valid;
    wire metadata_update_pending =
        metadata_write_enable0_q || metadata_write_enable1_q ||
        metadata_write_enable2_q || metadata_write_enable3_q;
    wire cache_update_pending = reserve_valid || fill_write_valid ||
        fill_write_valid_q || fill_commit_valid || fill_abort_valid ||
        metadata_update_pending || last_line_update_valid_q;
    wire fast_lookup_accept = lookup_valid && ready && !flush &&
        !ordinary_busy && last_line_valid &&
        !cache_update_pending &&
        lookup_addr[ADDR_WIDTH-1:LINE_OFFSET_BITS] == last_line_addr;
    wire ordinary_lookup_accept =
        lookup_valid && ready && !flush && !fast_lookup_accept;

    always @(posedge clk) begin
        if (!resetn || flush || clear_active) begin
            ordinary_tail_busy_q <= 1'b0;
            fast_response_valid <= 1'b0;
        end else begin
            ordinary_tail_busy_q <= lookup_input_valid || stage1_valid ||
                tag_stage_valid || match_stage_valid || stage2_valid || stage3_valid;
            fast_response_valid <= fast_lookup_accept;
        end
    end

`ifndef SYNTHESIS
    // Cross-check physical validity against independently counted admissions
    // and retirements, including when both happen on the same edge.
    reg [2:0] sim_ordinary_count;
    always @(posedge clk) begin
        if (!resetn || flush || clear_active)
            sim_ordinary_count <= 3'd0;
        else case ({ordinary_lookup_accept, response_valid})
            2'b10: sim_ordinary_count <= sim_ordinary_count + 3'd1;
            2'b01: sim_ordinary_count <= sim_ordinary_count - 3'd1;
            default: begin end
        endcase
    end
    wire [3:0] ordinary_pipeline_population =
        {3'd0, lookup_input_valid} + {3'd0, stage1_valid} +
        {3'd0, tag_stage_valid} + {3'd0, match_stage_valid} +
        {3'd0, stage2_valid} + {3'd0, stage3_valid} +
        {3'd0, response_valid};
    always @(posedge clk) begin
        if (resetn && !flush && !clear_active) begin
            if ({1'b0, sim_ordinary_count} !==
                    ordinary_pipeline_population)
                $error("Texture L1 ordinary request population mismatch");
            if (ordinary_busy !== (sim_ordinary_count != 3'd0))
                $error("Texture L1 ordinary busy disagrees with request count");
            if (fast_response_valid && response_valid)
                $error("Texture L1 fast and ordinary responses collided");
        end
    end
`endif

    // Flush is only issued at a quiescent renderer boundary. The registered
    // clear state blocks admission from the following cycle onward, avoiding a
    // high-fanout flush path through ready and the parent TMU state machine.
    assign ready = resetn && !clear_active &&
        !metadata_clear_pending;

    always @* begin
        metadata_write_enable0 = 1'b0;
        metadata_write_enable1 = 1'b0;
        metadata_write_enable2 = 1'b0;
        metadata_write_enable3 = 1'b0;
        metadata_write_addr0 = {SET_INDEX_WIDTH{1'b0}};
        metadata_write_addr1 = {SET_INDEX_WIDTH{1'b0}};
        metadata_write_addr2 = {SET_INDEX_WIDTH{1'b0}};
        metadata_write_addr3 = {SET_INDEX_WIDTH{1'b0}};
        metadata_write_data0 = {METADATA_WIDTH{1'b0}};
        metadata_write_data1 = {METADATA_WIDTH{1'b0}};
        metadata_write_data2 = {METADATA_WIDTH{1'b0}};
        metadata_write_data3 = {METADATA_WIDTH{1'b0}};

        if (clear_active) begin
            metadata_write_enable0 = 1'b1;
            metadata_write_enable1 = 1'b1;
            metadata_write_enable2 = 1'b1;
            metadata_write_enable3 = 1'b1;
            metadata_write_addr0 = clear_set;
            metadata_write_addr1 = clear_set;
            metadata_write_addr2 = clear_set;
            metadata_write_addr3 = clear_set;
        end else begin
            if (reserve_valid) begin
                case (reserve_way)
                    2'd0: begin
                        metadata_write_enable0 = 1'b1;
                        metadata_write_addr0 = reserve_set;
                        metadata_write_data0 =
                            {1'b0, 1'b1, {TAG_WIDTH{1'b0}}};
                    end
                    2'd1: begin
                        metadata_write_enable1 = 1'b1;
                        metadata_write_addr1 = reserve_set;
                        metadata_write_data1 =
                            {1'b0, 1'b1, {TAG_WIDTH{1'b0}}};
                    end
                    2'd2: begin
                        metadata_write_enable2 = 1'b1;
                        metadata_write_addr2 = reserve_set;
                        metadata_write_data2 =
                            {1'b0, 1'b1, {TAG_WIDTH{1'b0}}};
                    end
                    default: begin
                        metadata_write_enable3 = 1'b1;
                        metadata_write_addr3 = reserve_set;
                        metadata_write_data3 =
                            {1'b0, 1'b1, {TAG_WIDTH{1'b0}}};
                    end
                endcase
            end

            if (fill_abort_valid) begin
                case (fill_abort_way)
                    2'd0: begin
                        metadata_write_enable0 = 1'b1;
                        metadata_write_addr0 = fill_abort_set;
                        metadata_write_data0 = {METADATA_WIDTH{1'b0}};
                    end
                    2'd1: begin
                        metadata_write_enable1 = 1'b1;
                        metadata_write_addr1 = fill_abort_set;
                        metadata_write_data1 = {METADATA_WIDTH{1'b0}};
                    end
                    2'd2: begin
                        metadata_write_enable2 = 1'b1;
                        metadata_write_addr2 = fill_abort_set;
                        metadata_write_data2 = {METADATA_WIDTH{1'b0}};
                    end
                    default: begin
                        metadata_write_enable3 = 1'b1;
                        metadata_write_addr3 = fill_abort_set;
                        metadata_write_data3 = {METADATA_WIDTH{1'b0}};
                    end
                endcase
            end

            if (fill_commit_valid) begin
                case (fill_commit_way)
                    2'd0: begin
                        metadata_write_enable0 = 1'b1;
                        metadata_write_addr0 = fill_commit_set;
                        metadata_write_data0 =
                            {1'b1, 1'b0, fill_commit_tag};
                    end
                    2'd1: begin
                        metadata_write_enable1 = 1'b1;
                        metadata_write_addr1 = fill_commit_set;
                        metadata_write_data1 =
                            {1'b1, 1'b0, fill_commit_tag};
                    end
                    2'd2: begin
                        metadata_write_enable2 = 1'b1;
                        metadata_write_addr2 = fill_commit_set;
                        metadata_write_data2 =
                            {1'b1, 1'b0, fill_commit_tag};
                    end
                    default: begin
                        metadata_write_enable3 = 1'b1;
                        metadata_write_addr3 = fill_commit_set;
                        metadata_write_data3 =
                            {1'b1, 1'b0, fill_commit_tag};
                    end
                endcase
            end
        end
    end

    always @* begin
        if (match_stage_invalid_available[0])
            match_stage_fill_way = 2'd0;
        else if (match_stage_invalid_available[1])
            match_stage_fill_way = 2'd1;
        else if (match_stage_invalid_available[2])
            match_stage_fill_way = 2'd2;
        else if (match_stage_invalid_available[3])
            match_stage_fill_way = 2'd3;
        else begin
            case (match_stage_victim)
                2'd0: begin
                    if (match_stage_available[0])
                        match_stage_fill_way = 2'd0;
                    else if (match_stage_available[1])
                        match_stage_fill_way = 2'd1;
                    else if (match_stage_available[2])
                        match_stage_fill_way = 2'd2;
                    else
                        match_stage_fill_way = 2'd3;
                end
                2'd1: begin
                    if (match_stage_available[1])
                        match_stage_fill_way = 2'd1;
                    else if (match_stage_available[2])
                        match_stage_fill_way = 2'd2;
                    else if (match_stage_available[3])
                        match_stage_fill_way = 2'd3;
                    else
                        match_stage_fill_way = 2'd0;
                end
                2'd2: begin
                    if (match_stage_available[2])
                        match_stage_fill_way = 2'd2;
                    else if (match_stage_available[3])
                        match_stage_fill_way = 2'd3;
                    else if (match_stage_available[0])
                        match_stage_fill_way = 2'd0;
                    else
                        match_stage_fill_way = 2'd1;
                end
                default: begin
                    if (match_stage_available[3])
                        match_stage_fill_way = 2'd3;
                    else if (match_stage_available[0])
                        match_stage_fill_way = 2'd0;
                    else if (match_stage_available[1])
                        match_stage_fill_way = 2'd1;
                    else
                        match_stage_fill_way = 2'd2;
                end
            endcase
        end
    end

    assign lookup_rsp_valid = fast_response_valid || response_valid;
    assign lookup_rsp_hit = fast_response_valid || response_hit;
    // Keep replay and fast forwarding outside the inferred memory output
    // registers so the existing packed UltraRAM template remains intact.
    // Fast admission excludes a pending last-line update and every older
    // ordinary request, keeping this data/identity stable until consumption.
    assign lookup_rsp_data = fast_response_valid ? last_line_data :
        response_replay ? response_replay_data :
        {response_cache_data_hi, response_cache_data_lo};
    assign lookup_decode_data = decode_forward_q ?
        decode_forward_data_q : decode_cache_data_q;

    // The Fury consumer uses one word per tap. Decode its source and word
    // together on the same edge as both lines, leaving URAM DOUT connected
    // directly to its capture register. Each decoded enable selects 32 bits.
    (* KEEP = "TRUE" *) reg [3:0] decode_cache_word_q;
    (* KEEP = "TRUE" *) reg [3:0] decode_forward_word_q;
    wire [31:0] decode_word_part [0:3];
    genvar word_index;
    generate
        for (word_index = 0; word_index < 4; word_index = word_index + 1) begin : select_decode_word
            always @(posedge clk) begin
                if (lookup_rsp_valid) begin
                    decode_cache_word_q[word_index] <= !fast_response_valid &&
                        !response_replay && response_word == word_index;
                    decode_forward_word_q[word_index] <= fast_response_valid ?
                        lookup_input_addr[3:2] == word_index :
                        response_replay && response_word == word_index;
                end
            end
            assign decode_word_part[word_index] =
                ({32{decode_cache_word_q[word_index]}} &
                 decode_cache_data_q[32*word_index +: 32]) |
                ({32{decode_forward_word_q[word_index]}} &
                 decode_forward_data_q[32*word_index +: 32]);
        end
    endgenerate
    assign lookup_decode_word = decode_word_part[0] | decode_word_part[1] |
                                decode_word_part[2] | decode_word_part[3];
    assign lookup_rsp_token = fast_response_valid ?
        lookup_input_token : response_token;
    assign lookup_rsp_line_addr = fast_response_valid ?
        {last_line_addr, 4'd0} : response_line_addr;
    assign lookup_rsp_set = fast_response_valid ?
        last_line_addr[SET_INDEX_WIDTH-1:0] : response_set;
    assign lookup_rsp_tag = fast_response_valid ?
        last_line_addr[ADDR_WIDTH-LINE_OFFSET_BITS-1:SET_INDEX_WIDTH] :
        response_tag;
    assign lookup_rsp_beat = fast_response_valid ? 2'd0 : response_beat;
    assign lookup_rsp_word = fast_response_valid ?
        lookup_input_addr[3:2] : response_word;
    assign lookup_rsp_byte = fast_response_valid ?
        lookup_input_addr[1:0] : response_byte;
    assign lookup_rsp_way = fast_response_valid ? last_line_way : response_way;
    // Reservation consumes fill_way only on a miss. A fast hit identifies
    // its existing resident way and never allocates a replacement.
    assign lookup_rsp_fill_way = fast_response_valid ?
        last_line_way : response_fill_way;

    // Pipeline payload is visible only through its corresponding valid bit.
    // Keep these wide registers outside reset/flush control so the 480 MHz
    // datapath does not inherit the cache-clear control tree as a clock enable.
    always @(posedge clk) begin
        fill_write_set_q <= fill_write_set;
        fill_write_way_q <= fill_write_way;
        fill_write_data_q <= fill_write_data;

        metadata_write_addr0_q <= metadata_write_addr0;
        metadata_write_addr1_q <= metadata_write_addr1;
        metadata_write_addr2_q <= metadata_write_addr2;
        metadata_write_addr3_q <= metadata_write_addr3;
        metadata_write_data0_q <= metadata_write_data0;
        metadata_write_data1_q <= metadata_write_data1;
        metadata_write_data2_q <= metadata_write_data2;
        metadata_write_data3_q <= metadata_write_data3;

        // These registers capture every accepted request on the same edge
        // as fast_response_valid. A fast hit can return its token and byte
        // offset directly from here, including on consecutive hits.
        if (lookup_valid && ready) begin
            lookup_input_addr <= lookup_addr;
            lookup_input_token <= lookup_token;
        end

        if (stage3_valid) begin
            response_hit <= stage3_hit;
            response_token <= stage3_token;
            response_line_addr <= stage3_line_addr;
            response_set <= stage3_set;
            response_tag <= stage3_tag;
            response_beat <= stage3_beat;
            response_word <= stage3_word;
            response_byte <= stage3_byte;
            response_way <= stage3_way;
            response_fill_way <= stage3_fill_way;
            response_replay <= stage3_replay;
            response_replay_data <= stage3_replay_data;
        end

        // Every last-line capture is an ordinary valid hit. Its data is
        // already in decode_cache_data_q when this update commits.
        if (last_line_capture) begin
            last_line_update_addr_q <=
                response_line_addr[ADDR_WIDTH-1:4];
            last_line_update_way_q <= response_way;
        end

        if (lookup_rsp_valid) begin
            decode_cache_data_q <= {response_cache_data_hi, response_cache_data_lo};
            decode_forward_data_q <= fast_response_valid ?
                last_line_data : response_replay_data;
            decode_forward_q <= fast_response_valid || response_replay;
        end

        if (lookup_input_valid) begin
            stage1_token <= lookup_input_token;
            stage1_line_addr <= {
                lookup_input_addr[ADDR_WIDTH-1:LINE_OFFSET_BITS],
                {LINE_OFFSET_BITS{1'b0}}};
            stage1_set <= request_set;
            stage1_tag <= request_tag;
            stage1_beat <= 2'd0;
            stage1_word <= lookup_input_addr[3:2];
            stage1_byte <= lookup_input_addr[1:0];
            stage1_victim <= replacement_way;
        end

        if (stage1_valid) begin
            tag_stage_token <= stage1_token;
            tag_stage_line_addr <= stage1_line_addr;
            tag_stage_set <= stage1_set;
            tag_stage_tag <= stage1_tag;
            tag_compare0_q <= stage1_tag;
            tag_compare1_q <= stage1_tag;
            tag_compare2_q <= stage1_tag;
            tag_compare3_q <= stage1_tag;
            tag_stage_beat <= stage1_beat;
            tag_stage_word <= stage1_word;
            tag_stage_byte <= stage1_byte;
            tag_stage_metadata0 <= stage1_metadata0;
            tag_stage_metadata1 <= stage1_metadata1;
            tag_stage_metadata2 <= stage1_metadata2;
            tag_stage_metadata3 <= stage1_metadata3;
            tag_stage_victim <= stage1_victim;
            tag_stage_replay <= last_line_valid &&
                stage1_line_addr[ADDR_WIDTH-1:LINE_OFFSET_BITS] ==
                last_line_addr;
            tag_stage_replay_data <= last_line_data;
            tag_stage_replay_way <= last_line_way;
        end

        if (tag_stage_valid) begin
            match_stage_token <= tag_stage_token;
            match_stage_line_addr <= tag_stage_line_addr;
            match_stage_set <= tag_stage_set;
            match_stage_tag <= tag_stage_tag;
            match_stage_beat <= tag_stage_beat;
            match_stage_word <= tag_stage_word;
            match_stage_byte <= tag_stage_byte;
            match_stage_hit_mask <= tag_stage_hit_mask;
            match_stage_way_valid <= tag_stage_way_valid;
            match_stage_way_reserved <= tag_stage_way_reserved;
            match_stage_victim <= tag_stage_victim;
            match_stage_replay <= tag_stage_replay;
            match_stage_replay_data <= tag_stage_replay_data;
            match_stage_replay_way <= tag_stage_replay_way;
        end

        if (match_stage_valid) begin
            stage2_hit <= match_stage_replay || match_stage_hit;
            stage2_token <= match_stage_token;
            stage2_line_addr <= match_stage_line_addr;
            stage2_set <= match_stage_set;
            stage2_tag <= match_stage_tag;
            stage2_beat <= match_stage_beat;
            stage2_word <= match_stage_word;
            stage2_byte <= match_stage_byte;
            stage2_way <= match_stage_selected_way;
            stage2_data_addr_lo <=
                {match_stage_set, match_stage_selected_way};
            stage2_data_addr_hi <=
                {match_stage_set, match_stage_selected_way};
            stage2_fill_way <= match_stage_fill_way;
            stage2_replay <= match_stage_replay;
            stage2_replay_data <= match_stage_replay_data;
        end

        if (stage2_valid) begin
            stage3_hit <= stage2_hit;
            stage3_token <= stage2_token;
            stage3_line_addr <= stage2_line_addr;
            stage3_set <= stage2_set;
            stage3_tag <= stage2_tag;
            stage3_beat <= stage2_beat;
            stage3_word <= stage2_word;
            stage3_byte <= stage2_byte;
            stage3_way <= stage2_way;
            stage3_fill_way <= stage2_fill_way;
            stage3_replay <= stage2_replay;
            stage3_replay_data <= stage2_replay_data;
        end

        if (last_line_update_valid_q) begin
            last_line_addr <= last_line_update_addr_q;
            last_line_data <= decode_cache_data_q;
            last_line_way <= last_line_update_way_q;
        end
    end

    always @(posedge clk) begin
        if (!resetn || flush || clear_active) begin
            fill_write_valid_q <= 1'b0;
        end else begin
            fill_write_valid_q <= fill_write_valid && ready;
        end
        // Cache-data contents are unreachable while metadata is being
        // invalidated. Let an already registered fill retire during the
        // reset/flush boundary instead of routing those controls across the
        // lane to the packed URAM EN_B input.
        if (fill_write_valid_q) begin
            cache_data_lo[{fill_write_set_q, fill_write_way_q}] <=
                fill_write_data_q[DATA_BANK_WIDTH-1:0];
            cache_data_hi[{fill_write_set_q, fill_write_way_q}] <=
                fill_write_data_q[DATA_WIDTH-1:DATA_BANK_WIDTH];
        end
        // Unconditional, reset-free memory pipeline: the address is already
        // held when no lookup is issued. Data sampled in a bubble is ignored
        // by the unchanged stage3/response valid pipeline. A real lookup
        // retains the same two read/capture edges, including read-first
        // simulation semantics for a coincident fill write.
        stage3_data_lo <= cache_data_lo[stage2_data_addr_lo];
        stage3_data_hi <= cache_data_hi[stage2_data_addr_hi];
        response_cache_data_lo <= stage3_data_lo;
        response_cache_data_hi <= stage3_data_hi;
    end

    always @(posedge clk) begin
        if (!resetn || flush || clear_active) begin
            response_valid <= 1'b0;
        end else begin
            response_valid <= stage3_valid;
        end
    end

    // Register metadata commands before the BRAM write ports. Reservation
    // matching is on the lookup response path; without this boundary the tag
    // comparison and MSHR arbitration directly drive BRAM WEA at 480 MHz.
    always @(posedge clk) begin
        if (!resetn) begin
            metadata_write_enable0_q <= 1'b0;
            metadata_write_enable1_q <= 1'b0;
            metadata_write_enable2_q <= 1'b0;
            metadata_write_enable3_q <= 1'b0;
            metadata_clear_pending <= 1'b0;
        end else begin
            metadata_write_enable0_q <= metadata_write_enable0;
            metadata_write_enable1_q <= metadata_write_enable1;
            metadata_write_enable2_q <= metadata_write_enable2;
            metadata_write_enable3_q <= metadata_write_enable3;
            metadata_clear_pending <= clear_active &&
                (metadata_write_enable0 || metadata_write_enable1 ||
                 metadata_write_enable2 || metadata_write_enable3);
        end
    end

    always @(posedge clk) begin
        if (!resetn || flush || clear_active) begin
            lookup_input_valid <= 1'b0;
        end else begin
            lookup_input_valid <= ordinary_lookup_accept;
        end

        if (metadata_write_enable0_q)
            metadata_way0[metadata_write_addr0_q] <=
                metadata_write_data0_q;
        if (metadata_write_enable1_q)
            metadata_way1[metadata_write_addr1_q] <=
                metadata_write_data1_q;
        if (metadata_write_enable2_q)
            metadata_way2[metadata_write_addr2_q] <=
                metadata_write_data2_q;
        if (metadata_write_enable3_q)
            metadata_way3[metadata_write_addr3_q] <=
                metadata_write_data3_q;

        if (lookup_input_valid) begin
            stage1_metadata0 <= metadata_way0[request_set];
            stage1_metadata1 <= metadata_way1[request_set];
            stage1_metadata2 <= metadata_way2[request_set];
            stage1_metadata3 <= metadata_way3[request_set];
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            clear_active <= 1'b1;
            clear_set <= {SET_INDEX_WIDTH{1'b0}};
            replacement_way <= 2'd0;
            stage1_valid <= 1'b0;
            tag_stage_valid <= 1'b0;
            match_stage_valid <= 1'b0;
            stage2_valid <= 1'b0;
            stage3_valid <= 1'b0;
            last_line_valid <= 1'b0;
            last_line_update_valid_q <= 1'b0;
        end else begin
            if (flush) begin
                clear_active <= 1'b1;
                clear_set <= {SET_INDEX_WIDTH{1'b0}};
                replacement_way <= 2'd0;
                stage1_valid <= 1'b0;
                tag_stage_valid <= 1'b0;
                match_stage_valid <= 1'b0;
                stage2_valid <= 1'b0;
                stage3_valid <= 1'b0;
                last_line_valid <= 1'b0;
                last_line_update_valid_q <= 1'b0;
            end else if (clear_active) begin
                stage1_valid <= 1'b0;
                tag_stage_valid <= 1'b0;
                match_stage_valid <= 1'b0;
                stage2_valid <= 1'b0;
                stage3_valid <= 1'b0;
                last_line_valid <= 1'b0;
                last_line_update_valid_q <= 1'b0;
                if (&clear_set)
                    clear_active <= 1'b0;
                else
                    clear_set <= clear_set + {{SET_INDEX_WIDTH-1{1'b0}}, 1'b1};
            end else begin
                last_line_update_valid_q <= last_line_capture;

                stage1_valid <= lookup_input_valid;
                tag_stage_valid <= stage1_valid;
                match_stage_valid <= tag_stage_valid;
                stage2_valid <= match_stage_valid;
                stage3_valid <= stage2_valid;

                if (last_line_update_valid_q) begin
                    last_line_valid <= 1'b1;
                end

                if (lookup_rsp_valid && lookup_rsp_hit) begin
                    replacement_way <= lookup_rsp_way + 2'd1;
                end

                if (reserve_valid) begin
                    replacement_way <= reserve_way + 2'd1;
                    last_line_valid <= 1'b0;
                end

                if (fill_commit_valid)
                    replacement_way <= fill_commit_way + 2'd1;
            end
        end
    end

endmodule
