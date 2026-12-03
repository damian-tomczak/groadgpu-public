// Explicit two-address diagnostic; never selected by the default DDR BIST.
// See docs/ddr-pair-diagnostic.md. Only a board reset starts a new epoch.
// A data mismatch is retained but does not hide the reverse write order.
module pcie_ddr_pair_bist #(
    parameter logic [32:0] MEMORY_BYTES = 33'h040000000,
    parameter integer TIMEOUT_CYCLES = 1000000,
    parameter integer CALIBRATION_TIMEOUT_CYCLES = 100000000
)(
    input wire clk, rst_n, app_reset, calib_complete, dma_fault,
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
    input wire [31:0] status_bytes,
    output reg [4607:0] observation_records,
    output wire [127:0] observation_summary,
    output reg observation_closed
);
    localparam [3:0] WAIT_CAL=0, DESCRIPTOR=1, WRITE_BEAT=2,
        READ_BEAT=3, RESULT=4, PASSED=5, FAILED=6;
    localparam [3:0] CAL_TIMEOUT=1, CAL_LOST=2, DMA_FAULT=3,
        NO_PROGRESS=4, DATA_MISMATCH=5, READ_FRAMING=6,
        BAD_STATUS=7, UNEXPECTED=8, BAD_COUNT=9, RESET_ABORT=10;
    localparam [31:0] ADDRESS_A=32'h00100000, ADDRESS_B=32'h04000000;

    function automatic [255:0] pattern(input [1:0] id);
        case(id)
            0:pattern=256'h8385e788443bd10cf679e6ac87f68211184c8bd92632690e31f4cce6dca88290;
            1:pattern=256'haaf5f66368de03e2d2f30dd3353d09bc63680073bfc68ddc6a28aa0188fd892d;
            2:pattern=256'ha06c53f92dd77de798d9e62c9abfb396872f164fee35451bb316c339ae0ea3cf;
            3:pattern=256'hbd497b8c11cc91c624763b565a43cf6fc22f0fc364161baddd9280bb508f9547;
        endcase
    endfunction
    function automatic [31:0] operation_address(input [3:0] op);
        case(op)
            0,1,3,7,9:operation_address=ADDRESS_A;
            default:operation_address=ADDRESS_B;
        endcase
    endfunction
    function automatic operation_write(input [3:0] op);
        operation_write=(op==0 || op==2 || op==5 || op==7);
    endfunction
    function automatic [1:0] operation_pattern(input [3:0] op);
        case(op)
            0,1,3:operation_pattern=0;
            2,4:operation_pattern=1;
            7,9:operation_pattern=2;
            default:operation_pattern=3;
        endcase
    endfunction
    function automatic [2:0] operation_slot(input [3:0] op);
        case(op)
            1:operation_slot=0;
            3:operation_slot=1;
            4:operation_slot=2;
            6:operation_slot=3;
            8:operation_slot=4;
            default:operation_slot=5;
        endcase
    endfunction

    reg [3:0] state, operation, completed_operations, abort_code;
    reg started, calibrated_seen, complete;
    reg [5:0] valid_mask, mismatch_mask;
    reg [31:0] watchdog, calibration_watchdog;
    wire available=rst_n&&!app_reset&&!observation_closed&&calib_complete&&!dma_fault;
    wire [2:0] read_slot=operation_slot(operation);
    wire [1:0] pattern_id=operation_pattern(operation);
    wire data_mismatch=(m_data!==diag_read_expected);
    wire framing_bad=(m_keep!==32'hffffffff || m_last!==1'b1);
    wire [255:0] data_xor=m_data^diag_read_expected;
    wire [31:0] bad_byte_mask;
    wire [7:0] bad_lane_mask;
    genvar i;
    generate
        for(i=0;i<32;i=i+1)begin:g_bytes
            assign bad_byte_mask[i]=|data_xor[8*i+:8];
        end
        for(i=0;i<8;i=i+1)begin:g_lanes
            assign bad_lane_mask[i]=|bad_byte_mask[4*i+:4];
        end
    endgenerate
    assign phase=state;
    assign test_busy=rst_n&&!app_reset&&!observation_closed;
    assign desc_valid=available&&state==DESCRIPTOR;
    assign desc_write=operation_write(operation);
    assign desc_addr=operation_address(operation);
    assign desc_bytes=32'd32;
    assign desc_tag=16'h2000|{12'd0,operation}|(desc_write ? 16'h4000 : 16'd0);
    assign s_valid=available&&state==WRITE_BEAT;
    assign s_data=pattern(pattern_id);
    assign s_keep=32'hffffffff;
    assign s_last=1'b1;
    assign m_ready=available&&state==READ_BEAT;
    assign status_ready=available&&state==RESULT;
    assign diag_read_expected=pattern(pattern_id);
    assign diag_read_mismatch=(available===1'b1)&&(state===READ_BEAT)&&
        ((m_valid&&m_ready)===1'b1)&&(status_valid===1'b0)&&!framing_bad&&data_mismatch;
    wire progress=(desc_valid&&desc_ready)||(s_valid&&s_ready)||
        (m_valid&&m_ready)||(status_valid&&status_ready);

    wire [767:0] record_candidate;
    assign record_candidate[255:0]=m_data;
    assign record_candidate[511:256]=diag_read_expected;
    assign record_candidate[512+0*32+:32]=desc_addr;
    assign record_candidate[512+1*32+:32]={6'd0,pattern_id,1'b0,read_slot,operation,desc_tag};
    assign record_candidate[512+2*32+:32]=write_beats;
    assign record_candidate[512+3*32+:32]=read_beats+32'd1;
    assign record_candidate[512+4*32+:32]=m_keep;
    assign record_candidate[512+5*32+:32]={17'd0,framing_bad,state,
        status_ready,status_valid,m_ready,m_valid,app_reset,dma_fault,
        calib_complete,m_last,data_mismatch,1'b1};
    assign record_candidate[512+6*32+:32]=bad_byte_mask;
    assign record_candidate[512+7*32+:32]={24'd0,bad_lane_mask};
    assign observation_summary={state,(abort_code==RESET_ABORT),test_pass,test_fail,complete,
        completed_operations,mismatch_mask,valid_mask,abort_code,error_code,
        first_bad_address,read_beats,write_beats};

    task automatic fail_test(input [3:0] code);
        begin
            if(error_code==0)begin
                error_code<=code;
                first_bad_address<=calibrated_seen ? desc_addr : 32'd0;
            end
            abort_code<=code;
            test_fail<=1;test_done<=1;test_pass<=0;
            state<=FAILED;observation_closed<=1;
        end
    endtask

    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin
            state<=WAIT_CAL;operation<=0;completed_operations<=0;abort_code<=0;
            started<=0;calibrated_seen<=0;complete<=0;
            valid_mask<=0;mismatch_mask<=0;watchdog<=0;calibration_watchdog<=0;
            test_done<=0;test_pass<=0;test_fail<=0;error_code<=0;
            first_bad_address<=0;write_beats<=0;read_beats<=0;
            observation_records<=0;observation_closed<=0;
        end else if(!observation_closed)begin
            // Local DDR reset cannot erase an earlier observation or rerun
            // against an unknown set of outstanding untagged APP responses.
            if(app_reset)begin
                if(started)fail_test(RESET_ABORT);
                else begin
                    state<=WAIT_CAL;calibrated_seen<=0;
                    watchdog<=0;calibration_watchdog<=0;
                end
            end else begin
                if(progress)watchdog<=0;
                else if(state!=WAIT_CAL)watchdog<=watchdog+1'b1;
                if(calibrated_seen && calib_complete!==1'b1)fail_test(CAL_LOST);
                else if(dma_fault!==1'b0)fail_test(DMA_FAULT);
                else if((state!=READ_BEAT && m_valid!==1'b0)||
                        (state!=RESULT && status_valid!==1'b0))fail_test(UNEXPECTED);
                else if(state!=WAIT_CAL && progress!==1'b1 && watchdog>=TIMEOUT_CYCLES-1)
                    fail_test(NO_PROGRESS);
                else case(state)
                    WAIT_CAL:begin
                        if(calib_complete===1'b1)begin
                            calibrated_seen<=1;state<=DESCRIPTOR;watchdog<=0;
                        end else if(calibration_watchdog>=CALIBRATION_TIMEOUT_CYCLES-1)
                            fail_test(CAL_TIMEOUT);
                        else calibration_watchdog<=calibration_watchdog+1'b1;
                    end
                    DESCRIPTOR:if(desc_valid&&desc_ready)begin
                        started<=1;state<=desc_write ? WRITE_BEAT : READ_BEAT;
                    end
                    WRITE_BEAT:if(s_valid&&s_ready)begin
                        write_beats<=write_beats+1'b1;state<=RESULT;
                    end
                    READ_BEAT:if(m_valid&&m_ready)begin
                        read_beats<=read_beats+1'b1;
                        observation_records[read_slot*768+:768]<=record_candidate;
                        valid_mask[read_slot]<=1;
                        if(data_mismatch)mismatch_mask[read_slot]<=1;
                        if(framing_bad)fail_test(READ_FRAMING);
                        else begin
                            if(data_mismatch && error_code==0)begin
                                error_code<=DATA_MISMATCH;first_bad_address<=desc_addr;
                            end
                            state<=RESULT;
                        end
                    end
                    RESULT:if(status_valid===1'b1)begin
                        if(status_code!==4'd0 || status_tag!==desc_tag || status_bytes!==32'd32)
                            fail_test(BAD_STATUS);
                        else begin
                            completed_operations<=completed_operations+1'b1;
                            if(operation<9)begin
                                operation<=operation+4'd1;state<=DESCRIPTOR;
                            end else if(write_beats!==32'd4 || read_beats!==32'd6 || valid_mask!==6'h3f)
                                fail_test(BAD_COUNT);
                            else begin
                                complete<=1;test_done<=1;observation_closed<=1;
                                test_fail<=|mismatch_mask;test_pass<=!(|mismatch_mask);
                                state<=(|mismatch_mask) ? FAILED : PASSED;
                            end
                        end
                    end else if(status_valid!==1'b0)fail_test(UNEXPECTED);
                    default:fail_test(UNEXPECTED);
                endcase
            end
        end
    end

    initial begin
        if(MEMORY_BYTES<33'h004000020 || MEMORY_BYTES>33'h080000000 || MEMORY_BYTES[4:0]!=0)
            $fatal(1,"Pair diagnostic aperture must include64MiB+32bytes and be32-byte aligned");
        if(TIMEOUT_CYCLES<1 || CALIBRATION_TIMEOUT_CYCLES<1)
            $fatal(1,"Pair diagnostic timeouts must be positive");
    end
endmodule
