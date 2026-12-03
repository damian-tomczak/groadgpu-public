// Bounded ready/valid CDC FIFO for descriptors or packed data/keep/last beats.
// One reset_async resets the ENTIRE transaction epoch in both clock domains.
// It asserts asynchronously and releases through two flops per domain; each
// side additionally waits for synchronized peer readiness. Independent local
// resets are deliberately not supported. Data in flight is discarded on reset.
//
// Gray synchronization requires physical max-delay/skew constraints and CDC
// review in the combined board design. ASYNC_REG is intent, not sign-off.
module taau_async_fifo #(
    parameter integer WIDTH = 256,
    parameter integer DEPTH = 8,
    parameter integer SYNC_PEEK_HEAD = 0,
    parameter integer SHARED_DOMAIN_RESETS = 0,
    parameter integer FF_STORAGE = 0,
    parameter integer MASK_INVALID_OUTPUT = 1,
    parameter integer OWNED_HEAD_STAGE = 0,
    parameter integer SOURCE_CDC_FALLING_EDGE = 0,
    parameter integer DEST_CDC_FALLING_EDGE = 0,
    parameter integer PREFETCH_FREE_SLOT = 0
) (
    input wire reset_async,
    input wire s_clk,
    input wire s_valid,
    output wire s_ready,
    input wire [WIDTH-1:0] s_data,
    output wire s_online,
    input wire m_clk,
    output wire m_valid,
    input wire m_ready,
    output wire [WIDTH-1:0] m_data,
    output wire m_online,
    // Opt-in only: already released locally after the same raw epoch request.
    input wire s_domain_reset, input wire m_domain_reset
);
    localparam integer ADDRESS_BITS = DEPTH > 1 ? $clog2(DEPTH) : 1;
    localparam integer POINTER_BITS = ADDRESS_BITS + 1;
    localparam [POINTER_BITS-1:0] FULL_XOR = {2'b11, {(POINTER_BITS-2){1'b0}}};

`ifndef SYNTHESIS
    initial begin
        if (WIDTH < 1 || DEPTH < 2 || (DEPTH & (DEPTH-1)) != 0)
            $fatal(1, "taau_async_fifo requires WIDTH >= 1 and power-of-two DEPTH >= 2");
    end
`endif

    // Default instances retain their original two local release chains.
    // A shared reset is legal only when it is produced by the same raw epoch
    // request, same clock and same two-edge chain already present in the caller.
    // It must never be fed back into another two-edge release synchronizer.
    (* syn_keep=1, syn_dont_touch=1 *) wire s_reset_async_leaf;
    (* syn_keep=1, syn_dont_touch=1 *) wire m_reset_async_leaf;
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [1:0] s_reset_pipe, m_reset_pipe;
    wire s_reset, m_reset;
    generate if (SHARED_DOMAIN_RESETS) begin : gen_shared_domain_resets
        assign s_reset=s_domain_reset;
        assign m_reset=m_domain_reset;
    end else begin : gen_internal_domain_resets
        assign s_reset=s_reset_pipe[1];
        assign m_reset=m_reset_pipe[1];
        (* syn_keep=1, syn_dont_touch=1 *) LUT1 #(.INIT(2'h2)) s_reset_async_leaf_buffer (
            .I0(reset_async), .F(s_reset_async_leaf));
        (* syn_keep=1, syn_dont_touch=1 *) LUT1 #(.INIT(2'h2)) m_reset_async_leaf_buffer (
            .I0(reset_async), .F(m_reset_async_leaf));
        always @(posedge s_clk or posedge s_reset_async_leaf) begin
            if (s_reset_async_leaf) s_reset_pipe <= 2'b11;
            else s_reset_pipe <= {s_reset_pipe[0], 1'b0};
        end
        always @(posedge m_clk or posedge m_reset_async_leaf) begin
            if (m_reset_async_leaf) m_reset_pipe <= 2'b11;
            else m_reset_pipe <= {m_reset_pipe[0], 1'b0};
        end
    end endgenerate

    reg s_alive, m_alive;
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg m_alive_s1, m_alive_s2;
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg s_alive_m1, s_alive_m2;
    reg [POINTER_BITS-1:0] write_binary, write_gray;
    reg [POINTER_BITS-1:0] read_binary, read_gray;
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [POINTER_BITS-1:0] read_gray_s1, read_gray_s2;
    (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [POINTER_BITS-1:0] write_gray_m1, write_gray_m2;
    wire [POINTER_BITS-1:0] write_gray_crossing, read_gray_crossing;
    wire [POINTER_BITS-1:0] read_gray_local_handoff, write_gray_local_handoff;
    wire s_alive_crossing, m_alive_crossing;
    wire m_alive_local_handoff, s_alive_local_handoff;

    // The word bridge connects related50MHz and100MHz clocks. Its100MHz
    // endpoint can publish or sample crossings on the falling edge, halfway
    // between the coincident rising edges. Ownership and public handshakes
    // remain rising-edge state. The generic FIFO keeps its original edges.
    // This is a real register boundary, with half-cycle paths requiring STA.
    generate if (SOURCE_CDC_FALLING_EDGE) begin : gen_source_falling_publication
        (* syn_preserve=1 *) reg [POINTER_BITS-1:0] write_gray_published;
        (* syn_preserve=1 *) reg alive_published;
        always @(negedge s_clk or posedge s_reset) begin
            if(s_reset)begin write_gray_published<=0;alive_published<=0;end
            else begin write_gray_published<=write_gray;alive_published<=s_alive;end
        end
        assign write_gray_crossing=write_gray_published;
        assign s_alive_crossing=alive_published;
    end else begin : gen_source_direct_publication
        assign write_gray_crossing=write_gray;
        assign s_alive_crossing=s_alive;
    end endgenerate
    generate if (DEST_CDC_FALLING_EDGE) begin : gen_dest_falling_publication
        (* syn_preserve=1 *) reg [POINTER_BITS-1:0] read_gray_published;
        (* syn_preserve=1 *) reg alive_published;
        always @(negedge m_clk or posedge m_reset) begin
            if(m_reset)begin read_gray_published<=0;alive_published<=0;end
            else begin read_gray_published<=read_gray;alive_published<=m_alive;end
        end
        assign read_gray_crossing=read_gray_published;
        assign m_alive_crossing=alive_published;
    end else begin : gen_dest_direct_publication
        assign read_gray_crossing=read_gray;
        assign m_alive_crossing=m_alive;
    end endgenerate
    reg full, empty;
    wire write_fire = s_valid && s_ready;
    wire read_fire = m_valid && m_ready;
    wire [POINTER_BITS-1:0] next_write_binary = write_binary + write_fire;
    wire [POINTER_BITS-1:0] next_read_binary = read_binary + read_fire;
    wire [POINTER_BITS-1:0] next_write_gray = (next_write_binary >> 1) ^ next_write_binary;
    wire [POINTER_BITS-1:0] next_read_gray = (next_read_binary >> 1) ^ next_read_binary;

    // Precompute flag outcomes from registered pointer state before the late
    // accepted-event veto. Sized +0 deliberately preserves Verilog arithmetic
    // X propagation; using write_gray/read_gray or a direct XOR here would not
    // be equivalent for arbitrary partial-X binary pointer states.
    wire [POINTER_BITS-1:0] held_write_binary = write_binary + {POINTER_BITS{1'b0}};
    wire [POINTER_BITS-1:0] held_read_binary = read_binary + {POINTER_BITS{1'b0}};
    wire [POINTER_BITS-1:0] stepped_write_binary = write_binary + {{(POINTER_BITS-1){1'b0}},1'b1};
    wire [POINTER_BITS-1:0] stepped_read_binary = read_binary + {{(POINTER_BITS-1){1'b0}},1'b1};
    wire [POINTER_BITS-1:0] held_write_gray = (held_write_binary >> 1) ^ held_write_binary;
    wire [POINTER_BITS-1:0] held_read_gray = (held_read_binary >> 1) ^ held_read_binary;
    wire [POINTER_BITS-1:0] stepped_write_gray = (stepped_write_binary >> 1) ^ stepped_write_binary;
    wire [POINTER_BITS-1:0] stepped_read_gray = (stepped_read_binary >> 1) ^ stepped_read_binary;
    wire full_without_write_raw = held_write_gray == (read_gray_s2 ^ FULL_XOR);
    wire full_with_write_raw = stepped_write_gray == (read_gray_s2 ^ FULL_XOR);
    wire empty_without_read_raw = held_read_gray == write_gray_m2;
    wire empty_with_read_raw = stepped_read_gray == write_gray_m2;
    (* syn_keep=1, syn_dont_touch=1 *) wire full_without_write;
    (* syn_keep=1, syn_dont_touch=1 *) LUT1 #(.INIT(2'h2)) full_without_write_buffer (
        .I0(full_without_write_raw), .F(full_without_write));
    (* syn_keep=1, syn_dont_touch=1 *) wire full_with_write;
    (* syn_keep=1, syn_dont_touch=1 *) LUT1 #(.INIT(2'h2)) full_with_write_buffer (
        .I0(full_with_write_raw), .F(full_with_write));
    (* syn_keep=1, syn_dont_touch=1 *) wire empty_without_read;
    (* syn_keep=1, syn_dont_touch=1 *) LUT1 #(.INIT(2'h2)) empty_without_read_buffer (
        .I0(empty_without_read_raw), .F(empty_without_read));
    (* syn_keep=1, syn_dont_touch=1 *) wire empty_with_read;
    (* syn_keep=1, syn_dont_touch=1 *) LUT1 #(.INIT(2'h2)) empty_with_read_buffer (
        .I0(empty_with_read_raw), .F(empty_with_read));
    reg full_lookahead,empty_lookahead;
    // Plain case (not casex/casez) gives exact 0/1 branches. An X/Z event keeps
    // the original expression; no simulation-only or SYNTHESIS-only behavior.
    always @* begin
        case(write_fire)
            1'b0: full_lookahead=full_without_write;
            1'b1: full_lookahead=full_with_write;
            default: full_lookahead=next_write_gray == (read_gray_s2 ^ FULL_XOR);
        endcase
    end
    always @* begin
        case(read_fire)
            1'b0: empty_lookahead=empty_without_read;
            1'b1: empty_lookahead=empty_with_read;
            default: empty_lookahead=next_read_gray == write_gray_m2;
        endcase
    end

    // These final local reset FFs already assert asynchronously. A second
    // raw-reset term would bypass synchronized release and enter every
    // downstream VALID/READY/data cone through the online masks.
    assign s_online = !s_reset && s_alive && m_alive_s2;
    assign m_online = !m_reset && m_alive && s_alive_m2;
    assign s_ready = s_online && !full;
    wire owned_head_valid;
    assign m_valid = m_online && (OWNED_HEAD_STAGE ? owned_head_valid : !empty);

    // Default dual-clock storage with asynchronous read. An unread
    // location cannot be overwritten: only synchronized read-pointer progress
    // releases producer space. This is not a claimed inference of Gowin BSRAM.
    reg [WIDTH-1:0] storage [0:DEPTH-1];
    wire [WIDTH-1:0] head_current_data, head_next_data, legacy_head_data;
    generate if (FF_STORAGE) begin : gen_ff_storage
        // Explicit opt-in for very shallow FIFOs: one named, preserved scalar
        // FF per entry/bit, without a RAM write process or memory reset. Gowin
        // SUG550-2.4E 5.13 documents syn_preserve=1 as preserving a register.
        // Default instances keep their original inferred-memory implementation.
        wire [WIDTH-1:0] entries [0:DEPTH-1];
        wire [WIDTH*DEPTH-1:0] entries_flat;
        for (genvar entry=0; entry<DEPTH; entry=entry+1) begin : gen_entry
            localparam [ADDRESS_BITS-1:0] ENTRY_ADDRESS=entry;
            // An opt-in private producer may refresh its next free slot.
            // Full and address ownership remain mandatory. Only write_fire
            // advances/publishes the pointer, and its edge stores the accepted
            // payload before the falling-edge publication of that pointer.
            wire entry_write=!s_reset && !full &&
                ((!OWNED_HEAD_STAGE || write_fire) || PREFETCH_FREE_SLOT) &&
                (write_binary[ADDRESS_BITS-1:0] == ENTRY_ADDRESS);
            for (genvar bit_index=0; bit_index<WIDTH; bit_index=bit_index+1) begin : gen_bit
                (* syn_preserve=1 *) reg value;
                always @(posedge s_clk)
                    if(entry_write)value<=s_data[bit_index];
                if(SOURCE_CDC_FALLING_EDGE) begin : gen_falling_publication
                    // An accepted rising-edge write reaches the published
                    // payload bank together with its falling-edge Gray pointer.
                    // An unread slot stays owned until synchronized release.
                    (* syn_preserve=1 *) reg published_value;
                    always @(negedge s_clk)published_value<=value;
                    assign entries[entry][bit_index]=published_value;
                end else begin : gen_direct_publication
                    assign entries[entry][bit_index]=value;
                end
            end
            assign entries_flat[entry*WIDTH+:WIDTH]=entries[entry];
        end
        // A plain if with an X/Z index matches no entry and leaves ALL bits X,
        // exactly like a memory read with an unknown subscript. A ternary tree
        // would instead merge equal bits and change the four-state semantics.
        function automatic [WIDTH-1:0] select_entry(
            input [ADDRESS_BITS-1:0] address,input [WIDTH*DEPTH-1:0] data);
            integer entry_index;
            begin
                select_entry={WIDTH{1'bx}};
                for(entry_index=0;entry_index<DEPTH;entry_index=entry_index+1)
                    if(address == entry_index[ADDRESS_BITS-1:0])
                        select_entry=data[entry_index*WIDTH+:WIDTH];
            end
        endfunction
        assign head_current_data=select_entry(held_read_binary[ADDRESS_BITS-1:0],entries_flat);
        assign head_next_data=select_entry(stepped_read_binary[ADDRESS_BITS-1:0],entries_flat);
        assign legacy_head_data=select_entry(read_binary[ADDRESS_BITS-1:0],entries_flat);
    end else begin : gen_memory_storage
        always @(posedge s_clk) begin
            if (!s_reset && !full && ((!OWNED_HEAD_STAGE || write_fire) || PREFETCH_FREE_SLOT))
                storage[write_binary[ADDRESS_BITS-1:0]] <= s_data;
        end
        if(SOURCE_CDC_FALLING_EDGE) begin : gen_falling_publication
            (* syn_preserve=1 *) reg [WIDTH-1:0] published_storage [0:DEPTH-1];
            integer entry;
            always @(negedge s_clk)
                for(entry=0;entry<DEPTH;entry=entry+1)
                    published_storage[entry]<=storage[entry];
            assign head_current_data=published_storage[held_read_binary[ADDRESS_BITS-1:0]];
            assign head_next_data=published_storage[stepped_read_binary[ADDRESS_BITS-1:0]];
            assign legacy_head_data=published_storage[read_binary[ADDRESS_BITS-1:0]];
        end else begin : gen_direct_publication
            assign head_current_data=storage[held_read_binary[ADDRESS_BITS-1:0]];
            assign head_next_data=storage[stepped_read_binary[ADDRESS_BITS-1:0]];
            assign legacy_head_data=storage[read_binary[ADDRESS_BITS-1:0]];
        end
    end endgenerate
    // Two independent synchronous peeks remove the asynchronous wide read
    // mux from downstream payload/framing logic. Original pointer ownership
    // and accepted read_fire are unchanged; no entry is consumed speculatively.
    // Full-width +0/+1 above preserves arithmetic X propagation before index
    // truncation. An unknown accepted event makes original next_read_binary
    // entirely X, so the ordinary-case default is exactly an unknown head.
    generate if(OWNED_HEAD_STAGE) begin: gen_owned_head_stage
        // Publish the pointer only with the accepted source write, then wait
        // for its Gray synchronizer/empty decision before publishing an owned
        // public head. The guarded rising-edge capture selects only that owned
        // slot. The accepted slot stays owned
        // until the accepted OUTPUT advances read_binary; producer reuse must
        // still wait for synchronized read-pointer progress. No speculative
        // pointer advance or public-head update occurs under backpressure.
        // There is one receiver-cycle refill bubble after each output. The
        // held-data crossing still needs board-level physical CDC review;
        // this is not a timing exception or a bank of bitwise synchronizers.
        reg [WIDTH-1:0] head;
        reg head_valid;
        assign owned_head_valid=head_valid;
        always @(posedge m_clk or posedge m_reset) begin
            if(m_reset)head_valid<=1'b0;
            else if(read_fire)head_valid<=1'b0;
            else if(m_online && !empty && !head_valid)head_valid<=1'b1;
        end
        // read_binary advances on an accepted rising edge. The next rising
        // edge captures the next owned slot after a full receiver period.
        // Gray publication/synchronization retains its selected clock phase.
        always @(posedge m_clk)
            if(m_online && !empty && !head_valid)head<=legacy_head_data;
        if(MASK_INVALID_OUTPUT) begin: gen_mask_invalid_output
            assign m_data=m_valid ? head : {WIDTH{1'b0}};
        end else begin: gen_unmasked_private_head
            assign m_data=m_reset ? {WIDTH{1'b0}} : head;
        end
    end else if(SYNC_PEEK_HEAD) begin: gen_sync_peek_head
        assign owned_head_valid=1'b0;
        reg [WIDTH-1:0] peek_current,peek_next;
        (* syn_preserve=1 *) reg selected_next;
        reg [WIDTH-1:0] selected_head;
        always @(posedge m_clk) begin
            peek_current <= head_current_data;
            peek_next <= head_next_data;
        end
        always @(posedge m_clk or posedge m_reset)
            if(m_reset)selected_next<=1'b0;
            else selected_next<=read_fire;
        always @* begin
            case(selected_next)
                1'b0:selected_head=peek_current;
                1'b1:selected_head=peek_next;
                default:selected_head={WIDTH{1'bx}};
            endcase
        end
        // Public FIFOs keep zero payload whenever VALID is not asserted. A
        // private consumer may opt out of this empty/online-dependent wide
        // mask only when all payload/framing use is qualified by VALID. The
        // peek still has the original ownership and accepted-event semantics;
        // its invalid, non-reset contents are deliberately don't-care. Retain
        // the local reset overlay, including asynchronous stopped-clock reset.
        if (MASK_INVALID_OUTPUT) begin: gen_mask_invalid_output
            assign m_data=m_valid ? selected_head : {WIDTH{1'b0}};
        end else begin: gen_unmasked_private_head
            assign m_data=m_reset ? {WIDTH{1'b0}} : selected_head;
        end
    end else begin: gen_legacy_head
        assign owned_head_valid=1'b0;
        assign m_data = m_valid ? legacy_head_data : {WIDTH{1'b0}};
    end endgenerate

    // Reset distribution starts at each domain's final release FF. Keeping
    // raw reset only on the two synchronizer chains avoids a raw release
    // path to pointer CLEAR pins, while preserving stopped-clock assertion.
    generate if(SOURCE_CDC_FALLING_EDGE) begin : gen_source_falling_synchronizer
        // Retain a full source period between the two asynchronous stages.
        // The existing rising-edge register then hands their settled result
        // to rising-edge online/full logic without a mid-cycle release.
        (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg m_alive_s2_falling;
        (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [POINTER_BITS-1:0] read_gray_s2_falling;
        always @(negedge s_clk or posedge s_reset) begin
            if(s_reset)begin
                m_alive_s1<=0;read_gray_s1<=0;
                m_alive_s2_falling<=0;read_gray_s2_falling<=0;
            end else begin
                m_alive_s1<=m_alive_crossing;read_gray_s1<=read_gray_crossing;
                m_alive_s2_falling<=m_alive_s1;read_gray_s2_falling<=read_gray_s1;
            end
        end
        assign m_alive_local_handoff=m_alive_s2_falling;
        assign read_gray_local_handoff=read_gray_s2_falling;
    end else begin : gen_source_rising_synchronizer
        always @(posedge s_clk or posedge s_reset) begin
            if(s_reset)begin m_alive_s1<=0;read_gray_s1<=0;end
            else begin m_alive_s1<=m_alive_crossing;read_gray_s1<=read_gray_crossing;end
        end
        assign m_alive_local_handoff=m_alive_s1;
        assign read_gray_local_handoff=read_gray_s1;
    end endgenerate
    generate if(DEST_CDC_FALLING_EDGE) begin : gen_dest_falling_synchronizer
        (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg s_alive_m2_falling;
        (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [POINTER_BITS-1:0] write_gray_m2_falling;
        always @(negedge m_clk or posedge m_reset) begin
            if(m_reset)begin
                s_alive_m1<=0;write_gray_m1<=0;
                s_alive_m2_falling<=0;write_gray_m2_falling<=0;
            end else begin
                s_alive_m1<=s_alive_crossing;write_gray_m1<=write_gray_crossing;
                s_alive_m2_falling<=s_alive_m1;write_gray_m2_falling<=write_gray_m1;
            end
        end
        assign s_alive_local_handoff=s_alive_m2_falling;
        assign write_gray_local_handoff=write_gray_m2_falling;
    end else begin : gen_dest_rising_synchronizer
        always @(posedge m_clk or posedge m_reset) begin
            if(m_reset)begin s_alive_m1<=0;write_gray_m1<=0;end
            else begin s_alive_m1<=s_alive_crossing;write_gray_m1<=write_gray_crossing;end
        end
        assign s_alive_local_handoff=s_alive_m1;
        assign write_gray_local_handoff=write_gray_m1;
    end endgenerate
    always @(posedge s_clk or posedge s_reset) begin
        if (s_reset) begin
            s_alive <= 0; m_alive_s2 <= 0;
            read_gray_s2 <= 0;
            write_binary <= 0; write_gray <= 0; full <= 0;
        end else begin
            s_alive <= 1;
            m_alive_s2 <= m_alive_local_handoff;
            read_gray_s2 <= read_gray_local_handoff;
            write_binary <= next_write_binary;
            write_gray <= next_write_gray;
            full <= full_lookahead;
        end
    end
    always @(posedge m_clk or posedge m_reset) begin
        if (m_reset) begin
            m_alive <= 0; s_alive_m2 <= 0;
            write_gray_m2 <= 0;
            read_binary <= 0; read_gray <= 0; empty <= 1;
        end else begin
            m_alive <= 1;
            s_alive_m2 <= s_alive_local_handoff;
            write_gray_m2 <= write_gray_local_handoff;
            read_binary <= next_read_binary;
            read_gray <= next_read_gray;
            empty <= empty_lookahead;
        end
    end
endmodule
