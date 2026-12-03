// Autonomous DDR-only descriptor master. No PCIe signal participates here.
// Connect to frame_dma_ddr in the DDR application's clock/reset domain.
// A shared reset must also discard the DDR controller's outstanding traffic.
module pcie_ddr_bist #(
    parameter logic [32:0] MEMORY_BYTES = 33'h040000000,
    parameter integer CONTIGUOUS_BYTES = 8192,
    parameter integer INCLUDE_SPARSE = 1,
    parameter integer TIMEOUT_CYCLES = 1000000,
    parameter integer CALIBRATION_TIMEOUT_CYCLES = 100000000
)(
    input wire clk, rst, calib_complete, dma_fault,
    output wire test_busy,
    output reg test_done, test_pass, test_fail,
    output reg [3:0] error_code,
    output reg [31:0] first_bad_address,
    output wire [3:0] phase,
    output reg [31:0] write_beats, read_beats,
    output wire [255:0] diag_read_expected,
    output wire diag_read_mismatch,
    output wire desc_valid, input wire desc_ready,
    output wire desc_write,
    output wire [31:0] desc_addr, desc_bytes,
    output wire [15:0] desc_tag,
    output wire s_valid, input wire s_ready,
    output wire [255:0] s_data,
    output wire [31:0] s_keep,
    output wire s_last,
    input wire m_valid, output wire m_ready,
    input wire [255:0] m_data,
    input wire [31:0] m_keep,
    input wire m_last,
    input wire status_valid, output wire status_ready,
    input wire [3:0] status_code,
    input wire [15:0] status_tag,
    input wire [31:0] status_bytes
);
    localparam [3:0] WAIT_CAL=0, DESCRIPTOR=1, WRITE_BEAT=2,
        READ_BEAT=3, RESULT=4, PASSED=5, FAILED=6;
    localparam [3:0] CAL_TIMEOUT=1, CAL_LOST=2, DMA_FAULT=3,
        NO_PROGRESS=4, DATA_MISMATCH=5, READ_FRAMING=6,
        BAD_STATUS=7, UNEXPECTED=8, BAD_COUNT=9;
    localparam integer CONTIGUOUS_LOCATIONS=CONTIGUOUS_BYTES/32;

    // Test all selected locations before reading any of them. That ordering
    // detects aliases between selected addresses; immediate write/read pairs
    // would fail to do so. Sparse coverage is bounded, not a full-memory scan.
    function automatic integer sparse_locations();
        integer bit_index;
        reg [32:0] candidate;
        begin
            sparse_locations=0;
            if(INCLUDE_SPARSE)begin
                for(bit_index=5;bit_index<31;bit_index=bit_index+1)begin
                    candidate=33'd1<<bit_index;
                    if(candidate>=CONTIGUOUS_BYTES && candidate+33'd32<=MEMORY_BYTES &&
                       candidate!=MEMORY_BYTES-33'd32)
                        sparse_locations=sparse_locations+1;
                end
                if(MEMORY_BYTES>CONTIGUOUS_BYTES)
                    sparse_locations=sparse_locations+1;
            end
        end
    endfunction
    localparam integer LOCATIONS=CONTIGUOUS_LOCATIONS+sparse_locations();
    localparam [31:0] EXPECTED_BEATS=2*LOCATIONS;

    function automatic [31:0] location_address(input [15:0] index);
        integer bit_index, ordinal;
        reg [32:0] candidate;
        begin
            location_address=0;
            if(index<CONTIGUOUS_LOCATIONS)location_address={16'b0,index}<<5;
            else if(INCLUDE_SPARSE)begin
                ordinal=CONTIGUOUS_LOCATIONS;
                for(bit_index=5;bit_index<31;bit_index=bit_index+1)begin
                    candidate=33'd1<<bit_index;
                    if(candidate>=CONTIGUOUS_BYTES && candidate+33'd32<=MEMORY_BYTES &&
                       candidate!=MEMORY_BYTES-33'd32)begin
                        if(index==ordinal)location_address=candidate[31:0];
                        ordinal=ordinal+1;
                    end
                end
                if(index==ordinal && MEMORY_BYTES>CONTIGUOUS_BYTES)
                    location_address=MEMORY_BYTES-33'd32;
            end
        end
    endfunction

    function automatic [255:0] pattern(input [31:0] address,input invert);
        integer lane;
        reg [31:0] word_value;
        begin
            for(lane=0;lane<8;lane=lane+1)begin
                word_value=address^(32'h9e3779b9*(lane+1));
                pattern[32*lane+:32]=invert ? ~word_value : word_value;
            end
        end
    endfunction

    reg [3:0] state;
    reg [15:0] location_index;
    reg invert_pattern,write_phase,calibrated_seen;
    reg [31:0] watchdog,calibration_watchdog;
    // Decode the selected address when advancing the existing location, well
    // before its descriptor/data handshake. Keeping it beside location_index
    // removes the sparse-address decode from the read comparator and first-
    // failure capture paths without adding a state or changing transfer cycles.
    reg [31:0] address;
    assign phase=state;
    assign test_busy=!rst&&!test_done;
    wire available=!rst&&!test_fail&&calib_complete&&!dma_fault;
    assign desc_valid=available&&state==DESCRIPTOR;
    assign desc_write=write_phase;
    assign desc_addr=address;
    assign desc_bytes=32'd32;
    assign desc_tag={invert_pattern,write_phase,location_index[13:0]};
    assign s_valid=available&&state==WRITE_BEAT;
    assign s_data=pattern(address,invert_pattern);
    assign s_keep=32'hffffffff;
    assign s_last=1'b1;
    assign m_ready=available&&state==READ_BEAT;
    assign status_ready=available&&state==RESULT;
    wire progress=(desc_valid&&desc_ready)||(s_valid&&s_ready)||
        (m_valid&&m_ready)||(status_valid&&status_ready);

    // Passive same-edge observation of the existing DATA_MISMATCH branch.
    // A late test_fail publication no longer has the offending m_data beat.
    // Handshake makes calibration/DMA/no-progress priority unambiguous; a
    // simultaneous status event or malformed framing takes another BIST error.
    // These outputs do not feed the state machine or change its error policy.
    assign diag_read_expected=pattern(address,invert_pattern);
    assign diag_read_mismatch=(rst===1'b0)&&(test_fail===1'b0)&&
        (state===READ_BEAT)&&((m_valid&&m_ready)===1'b1)&&
        (status_valid===1'b0)&&(m_keep===32'hffffffff)&&(m_last===1'b1)&&
        (m_data!==diag_read_expected);

    task automatic fail_test(input [3:0] code);
        begin
            test_fail<=1;test_done<=1;test_pass<=0;error_code<=code;
            first_bad_address<=calibrated_seen ? address : 32'd0;
            state<=FAILED;
        end
    endtask

    always @(posedge clk)begin
        if(rst)begin
            state<=WAIT_CAL;location_index<=0;invert_pattern<=0;write_phase<=1;
            address<=0;
            calibrated_seen<=0;watchdog<=0;calibration_watchdog<=0;
            test_done<=0;test_pass<=0;test_fail<=0;error_code<=0;
            first_bad_address<=0;write_beats<=0;read_beats<=0;
        end else if(!test_fail)begin
            if(progress)watchdog<=0;
            else if(state!=WAIT_CAL&&state!=PASSED)watchdog<=watchdog+1'b1;
            // Loss after PASS also invalidates the completed test. No local
            // retry or clear is permitted; use the shared DDR recovery reset.
            if(calibrated_seen && calib_complete!==1'b1)fail_test(CAL_LOST);
            else if(dma_fault!==1'b0)fail_test(DMA_FAULT);
            else if((state!=READ_BEAT && m_valid!==1'b0)||
                    (state!=RESULT && status_valid!==1'b0))fail_test(UNEXPECTED);
            else if(state!=WAIT_CAL && state!=PASSED && progress!==1'b1 &&
                    watchdog>=TIMEOUT_CYCLES-1)fail_test(NO_PROGRESS);
            else case(state)
                WAIT_CAL:begin
                    if(calib_complete===1'b1)begin
                        calibrated_seen<=1;state<=DESCRIPTOR;watchdog<=0;
                    end else if(calibration_watchdog>=CALIBRATION_TIMEOUT_CYCLES-1)
                        fail_test(CAL_TIMEOUT);
                    else calibration_watchdog<=calibration_watchdog+1'b1;
                end
                DESCRIPTOR:if(desc_valid&&desc_ready)
                    state<=write_phase ? WRITE_BEAT : READ_BEAT;
                WRITE_BEAT:if(s_valid&&s_ready)begin
                    write_beats<=write_beats+1'b1;state<=RESULT;
                end
                READ_BEAT:if(m_valid&&m_ready)begin
                    read_beats<=read_beats+1'b1;
                    if(m_keep!==32'hffffffff || m_last!==1'b1)
                        fail_test(READ_FRAMING);
                    else if(m_data!==pattern(address,invert_pattern))fail_test(DATA_MISMATCH);
                    else state<=RESULT;
                end
                RESULT:if(status_valid===1'b1)begin
                    if(status_code!==4'd0 || status_tag!==desc_tag || status_bytes!==32'd32)
                        fail_test(BAD_STATUS);
                    else if(location_index+1<LOCATIONS)begin
                        location_index<=location_index+1'b1;
                        address<=location_address(location_index+16'd1);
                        state<=DESCRIPTOR;
                    end else if(write_phase)begin
                        location_index<=0;address<=0;write_phase<=0;state<=DESCRIPTOR;
                    end else if(!invert_pattern)begin
                        location_index<=0;address<=0;write_phase<=1;
                        invert_pattern<=1;state<=DESCRIPTOR;
                    end else if(write_beats!==EXPECTED_BEATS || read_beats!==EXPECTED_BEATS)
                        fail_test(BAD_COUNT);
                    else begin test_done<=1;test_pass<=1;state<=PASSED;end
                end else if(status_valid!==1'b0)fail_test(UNEXPECTED);
                PASSED:begin end
                default:fail_test(UNEXPECTED);
            endcase
        end
    end

    initial begin
        if(MEMORY_BYTES<32 || MEMORY_BYTES>33'h080000000 || MEMORY_BYTES[4:0]!=0)
            $fatal(1,"BIST memory aperture must be32-byte aligned,32bytes..2GiB");
        if(CONTIGUOUS_BYTES<32 || CONTIGUOUS_BYTES>8192 || CONTIGUOUS_BYTES%32!=0 ||
           CONTIGUOUS_BYTES>MEMORY_BYTES || LOCATIONS>16384)
            $fatal(1,"Invalid bounded BIST location parameters");
        if(TIMEOUT_CYCLES<1 || CALIBRATION_TIMEOUT_CYCLES<1)
            $fatal(1,"BIST timeouts must be positive");
    end
endmodule
