`timescale 1ns / 1ps

// Two-entry elastic channel buffer with no combinational READY path.
// Once primed it sustains one transfer per cycle; after a full-buffer stall it
// deliberately uses one drain cycle before accepting more input.
module mygpu_elastic_fifo2 #(
    parameter integer WIDTH = 1,
    parameter integer READY_REPLICA = 0,
    parameter integer PAYLOAD_CONTROL_REPLICAS = 1,
    parameter integer CIRCULAR_PAYLOAD = 0,
    parameter integer CAPTURE_FREE_SLOT = 0
) (
    input wire clk,
    input wire resetn,

    input wire [WIDTH-1:0] s_data,
    input wire s_valid,
    output wire s_ready,
    output wire s_ready_replica,

    output wire [WIDTH-1:0] m_data,
    output wire m_valid,
    input wire m_ready
);

    reg [1:0] count_q;
    (* KEEP = "TRUE" *) reg s_ready_q;
    wire [WIDTH-1:0] data0_bus;

    wire push = s_valid && s_ready;
    wire pop = m_valid && m_ready;

    assign s_ready = s_ready_q;
    assign m_data = data0_bus;
    assign m_valid = count_q != 2'd0;

    // Payload contents are don't-care when count_q is zero. Keeping this
    // process free of reset prevents the local reset release from entering the
    // clock enables of every bit in a wide channel buffer. Wide instances
    // use independent occupancy replicas for fixed-width payload banks. This
    // keeps one occupancy LUT from driving hundreds of CE pins at 480 MHz.
    generate
        genvar payload_bank;
        for (payload_bank = 0;
             payload_bank < PAYLOAD_CONTROL_REPLICAS;
             payload_bank = payload_bank + 1) begin : payload_banks
            localparam integer BANK_WIDTH =
                (WIDTH + PAYLOAD_CONTROL_REPLICAS - 1) /
                PAYLOAD_CONTROL_REPLICAS;
            localparam integer BANK_BASE = payload_bank * BANK_WIDTH;
            localparam integer BANK_BITS =
                (BANK_BASE + BANK_WIDTH <= WIDTH) ?
                    BANK_WIDTH : WIDTH - BANK_BASE;

            if (CIRCULAR_PAYLOAD != 0) begin : circular_storage
                (* SHREG_EXTRACT = "NO" *) reg [BANK_BITS-1:0] data0_q;
                (* SHREG_EXTRACT = "NO" *) reg [BANK_BITS-1:0] data1_q;
                // Replicate only the two pointer bits beside each payload
                // bank. A downstream pop changes the local read pointer, but
                // never drives the clock enable of the wide payload. This is
                // the GPU-style queue organization used on the 480 MHz TMU
                // request boundary.
                (* KEEP = "TRUE", DONT_TOUCH = "TRUE" *) reg write_ptr_q;
                (* KEEP = "TRUE", DONT_TOUCH = "TRUE" *) reg read_ptr_q;

                assign data0_bus[BANK_BASE +: BANK_BITS] =
                    read_ptr_q ? data1_q : data0_q;

                always @(posedge clk) begin
                    if (!resetn) begin
                        write_ptr_q <= 1'b0;
                        read_ptr_q <= 1'b0;
                    end else begin
                        if (push)
                            write_ptr_q <= !write_ptr_q;
                        if (pop)
                            read_ptr_q <= !read_ptr_q;
                    end
                end

                always @(posedge clk) begin
                    if (push) begin
                        if (write_ptr_q)
                            data1_q <=
                                s_data[BANK_BASE +: BANK_BITS];
                        else
                            data0_q <=
                                s_data[BANK_BASE +: BANK_BITS];
                    end
                end
            end else begin : shifting_storage
                (* SHREG_EXTRACT = "NO" *) reg [BANK_BITS-1:0] data0_q;
                (* SHREG_EXTRACT = "NO" *) reg [BANK_BITS-1:0] data1_q;
                (* KEEP = "TRUE", DONT_TOUCH = "TRUE" *)
                reg [1:0] payload_count_q;
                wire [1:0] payload_count =
                    PAYLOAD_CONTROL_REPLICAS == 1 ?
                        count_q : payload_count_q;
                // A shifting FIFO can sample the bus into a free slot before
                // SVALID is known. Only a real push makes that beat visible.
                // A stalled head is never free; popping a full FIFO still
                // moves the accepted tail to the head.
                wire capture_input = CAPTURE_FREE_SLOT != 0 ? s_ready : push;

                assign data0_bus[BANK_BASE +: BANK_BITS] = data0_q;

                if (PAYLOAD_CONTROL_REPLICAS != 1) begin : replicated_control
                    always @(posedge clk) begin
                        if (!resetn) begin
                            payload_count_q <= 2'd0;
                        end else begin
                            case ({push, pop})
                                2'b10:
                                    payload_count_q <=
                                        payload_count_q + 2'd1;
                                2'b01:
                                    payload_count_q <=
                                        payload_count_q - 2'd1;
                                default: begin end
                            endcase
                        end
                    end
                end

                always @(posedge clk) begin
                    case ({capture_input, pop})
                        2'b10: begin
                            if (payload_count == 2'd0)
                                data0_q <=
                                    s_data[BANK_BASE +: BANK_BITS];
                            else
                                data1_q <=
                                    s_data[BANK_BASE +: BANK_BITS];
                        end
                        2'b01: begin
                            if (payload_count == 2'd2)
                                data0_q <= data1_q;
                        end
                        2'b11: begin
                            // With registered READY, simultaneous replacement
                            // occurs only with one occupied entry.
                            data0_q <= s_data[BANK_BASE +: BANK_BITS];
                        end
                        default: begin end
                    endcase
                end
            end
        end
    endgenerate

    always @(posedge clk) begin
        if (!resetn) begin
            count_q <= 2'd0;
            s_ready_q <= 1'b1;
        end else begin
            case ({push, pop})
                2'b10: begin
                    count_q <= count_q + 2'd1;
                    s_ready_q <= count_q == 2'd0;
                end
                2'b01: begin
                    count_q <= count_q - 2'd1;
                    s_ready_q <= 1'b1;
                end
                default: begin end
            endcase
        end
    end

    generate
        if (READY_REPLICA != 0) begin : ready_replica_enabled
            // Keep a logically identical copy for distant control logic.  The
            // original READY remains beside the FIFO storage; this copy can be
            // placed beside its consumer without adding a protocol cycle.
            (* KEEP = "TRUE", DONT_TOUCH = "TRUE" *) reg s_ready_replica_q;

            always @(posedge clk) begin
                if (!resetn) begin
                    s_ready_replica_q <= 1'b1;
                end else begin
                    case ({push, pop})
                        2'b10:
                            s_ready_replica_q <= count_q == 2'd0;
                        2'b01:
                            s_ready_replica_q <= 1'b1;
                        default: begin end
                    endcase
                end
            end

            assign s_ready_replica = s_ready_replica_q;
        end else begin : ready_replica_disabled
            assign s_ready_replica = s_ready_q;
        end
    endgenerate

endmodule
