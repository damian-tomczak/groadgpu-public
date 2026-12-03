`timescale 1ns / 1ps

// Command words enter through the production control CDC and AXI memory
// interface. The reference checks architectural state and existing fault
// codes without depending on the representation of the opcode decoder.
module tb_mygpu_command_decode #(parameter integer FURY_PROFILE = 1);
    localparam [63:0] CONTROL_BASE = 64'h00ff0000;
    localparam [63:0] COMMAND_BASE = 64'h08000000;
    localparam [63:0] FRAME_BASE = 64'h90000000;
    localparam [63:0] PRESENT_BASE = 64'h93000000;
    localparam [63:0] VERTEX_BASE = 64'h10000000;
    localparam [63:0] INDEX_BASE = 64'h11000000;
    localparam [63:0] TEXTURE_BASE = 64'h98000000;
    localparam [31:0] CLEAR_COLOR = 32'he1133557;
    reg control_clk = 0, gpu_clk = 0, tmu_clk = 0, resetn = 0;
    always #2 control_clk = ~control_clk;
    always #1.25 gpu_clk = ~gpu_clk;
    initial begin #0.417; forever #1.041667 tmu_clk = ~tmu_clk; end
    reg [63:0] control_awaddr = 0;
    reg [127:0] control_wdata = 0;
    reg [15:0] control_wstrb = 0;
    reg control_awvalid = 0, control_wvalid = 0, control_bready = 0;
    wire control_awready, control_wready, control_bvalid;
    wire [5:0] control_bid;
    wire [1:0] control_bresp;
    wire [3:0] arid, awid;
    wire [63:0] araddr, awaddr;
    wire [7:0] arlen, awlen;
    wire [2:0] arsize;
    wire [1:0] arburst;
    wire arvalid, arready, rready, awvalid, awready, wvalid, wready;
    wire bready, wlast;
    wire [127:0] wdata;
    wire [15:0] wstrb;
    reg [3:0] rid = 0, bid = 0;
    reg [127:0] rdata = 0;
    reg [1:0] rresp = 0;
    reg rvalid = 0, rlast = 0, bvalid = 0;
    reg [127:0] commands [0:63];
    reg [127:0] vertices [0:5];
    reg [127:0] draws [0:6];
    reg [127:0] framebuffer [0:63];
    reg [127:0] presentbuffer [0:63];
    integer words = 1, injected_error_word = -1, header_fault = 0;
    integer cycle = 0, job_start_cycle, job_read_start, last_job_reads;
    integer last_job_cycles, jobs = 0, read_requests = 0;
    integer total_job_cycles = 0, ar_stalls = 0, r_stalls = 0, response_gaps = 0;
    integer opcode, size_index, high_bit, prefix_words, fault_code;
    integer sizes [0:9];
    reg [31:0] sequence_before;
    reg [63:0] signature = 64'h3141592653589793;
    reg [31:0] opcode_value;
    reg read_active = 0, write_active = 0, response_pending = 0;
    reg [63:0] read_address, write_address;
    reg [7:0] read_length, read_beat, write_length, write_beat;
    reg [3:0] read_id, write_id;
    integer read_due, response_due;
    reg hold_memory = 0;
    reg ar_was_stalled = 0, r_was_stalled = 0;
    reg [80:0] ar_held;
    reg [134:0] r_held;

    mygpu_raster_core #(
        .GPU_CLOCK_HZ(400000000), .TMU_CLOCK_HZ(480000000),
        .FURY_PROFILE(FURY_PROFILE), .CORRUPTION_DIAGNOSTICS(0)
    ) dut (
        .s_axi_aclk(control_clk), .s_axi_aresetn(resetn),
        .gpu_clk(gpu_clk), .gpu_resetn(resetn),
        .tmu_clk(tmu_clk), .tmu_resetn(resetn),
        .s_axi_awid(6'd1), .s_axi_awaddr(control_awaddr), .s_axi_awlen(8'd0),
        .s_axi_awsize(3'd2), .s_axi_awburst(2'd1), .s_axi_awlock(1'b0),
        .s_axi_awcache(4'd0), .s_axi_awprot(3'd0), .s_axi_awqos(4'd0),
        .s_axi_awvalid(control_awvalid), .s_axi_awready(control_awready),
        .s_axi_wdata(control_wdata), .s_axi_wstrb(control_wstrb),
        .s_axi_wlast(1'b1), .s_axi_wvalid(control_wvalid),
        .s_axi_wready(control_wready), .s_axi_bid(control_bid),
        .s_axi_bresp(control_bresp), .s_axi_bvalid(control_bvalid),
        .s_axi_bready(control_bready),
        .s_axi_arid(6'd0), .s_axi_araddr(64'd0), .s_axi_arlen(8'd0),
        .s_axi_arsize(3'd2), .s_axi_arburst(2'd1), .s_axi_arlock(1'b0),
        .s_axi_arcache(4'd0), .s_axi_arprot(3'd0), .s_axi_arqos(4'd0),
        .s_axi_arvalid(1'b0), .s_axi_rready(1'b0),
        .m_axi_arid(arid), .m_axi_araddr(araddr), .m_axi_arlen(arlen),
        .m_axi_arsize(arsize), .m_axi_arburst(arburst),
        .m_axi_arvalid(arvalid), .m_axi_arready(arready),
        .m_axi_rid(rid), .m_axi_rdata(rdata), .m_axi_rresp(rresp),
        .m_axi_rlast(rlast), .m_axi_rvalid(rvalid), .m_axi_rready(rready),
        .m_axi_awid(awid), .m_axi_awaddr(awaddr), .m_axi_awlen(awlen),
        .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(wlast),
        .m_axi_wvalid(wvalid), .m_axi_wready(wready),
        .m_axi_bid(bid), .m_axi_bresp(2'd0),
        .m_axi_bvalid(bvalid), .m_axi_bready(bready)
    );

    function automatic [127:0] read_memory(input [63:0] address);
        if (address >= COMMAND_BASE && address < COMMAND_BASE + 1024)
            read_memory = commands[(address - COMMAND_BASE) >> 4];
        else if (address >= VERTEX_BASE && address < VERTEX_BASE + 96)
            read_memory = vertices[(address - VERTEX_BASE) >> 4];
        else if (address >= INDEX_BASE && address < INDEX_BASE + 112)
            read_memory = draws[(address - INDEX_BASE) >> 4];
        else if (address >= FRAME_BASE && address < FRAME_BASE + 1024)
            read_memory = framebuffer[(address - FRAME_BASE) >> 4];
        else if (address >= PRESENT_BASE && address < PRESENT_BASE + 1024)
            read_memory = presentbuffer[(address - PRESENT_BASE) >> 4];
        else begin
            $fatal(1, "Command fixture read outside memory %h", address);
            read_memory = 0;
        end
    endfunction

    task automatic write_memory(input [63:0] address,
                                 input [127:0] value, input [15:0] strobe);
        reg [127:0] updated;
        begin
            updated = read_memory(address);
            for (integer lane = 0; lane < 16; lane++)
                if (strobe[lane]) updated[lane*8 +: 8] = value[lane*8 +: 8];
            if (address >= FRAME_BASE && address < FRAME_BASE + 1024)
                framebuffer[(address - FRAME_BASE) >> 4] = updated;
            else if (address >= PRESENT_BASE && address < PRESENT_BASE + 1024)
                presentbuffer[(address - PRESENT_BASE) >> 4] = updated;
            else $fatal(1, "Command fixture wrote immutable memory %h", address);
        end
    endtask

    assign arready = !hold_memory && !read_active && !rvalid && cycle % 9 >= 3;
    assign awready = !write_active && !response_pending && !bvalid && cycle % 11 < 3;
    assign wready = write_active && cycle % 17 < 3;
    always @(posedge gpu_clk) begin
        cycle <= cycle + 1;
        if (cycle > 400000)
            $fatal(1, "Command regression watchdog jobs=%0d state=%0d", jobs, dut.render_state);
        if (!resetn) begin
            read_active <= 0;
            rvalid <= 0;
            write_active <= 0;
            bvalid <= 0;
            response_pending <= 0;
            ar_was_stalled <= 0;
            r_was_stalled <= 0;
        end else begin
            if (ar_was_stalled &&
                (!arvalid || {arid, araddr, arlen, arsize, arburst} !== ar_held))
                $fatal(1, "Command AR changed under backpressure");
            ar_was_stalled <= arvalid && !arready;
            ar_held <= {arid, araddr, arlen, arsize, arburst};
            if (r_was_stalled && (!rvalid || {rid, rlast, rresp, rdata} !== r_held))
                $fatal(1, "Command memory response changed under backpressure");
            r_was_stalled <= rvalid && !rready;
            r_held <= {rid, rlast, rresp, rdata};
            if (arvalid && !arready) ar_stalls <= ar_stalls + 1;
            if (rvalid && !rready) r_stalls <= r_stalls + 1;
            if (read_active && !rvalid) response_gaps <= response_gaps + 1;
            if (arvalid && arready) begin
                read_active <= 1;
                read_address <= araddr;
                read_id <= arid;
                read_length <= arlen;
                read_beat <= 0;
                read_due <= cycle + 2 + cycle % 5;
                read_requests <= read_requests + 1;
            end
            if (rvalid && rready) begin
                rvalid <= 0;
                if (rlast) read_active <= 0;
                else begin
                    read_address <= read_address + 16;
                    read_beat <= read_beat + 1;
                    read_due <= cycle + 1 + cycle % 3;
                end
            end
            if (read_active && !rvalid && !hold_memory && cycle >= read_due) begin
                rid <= read_id;
                rvalid <= 1;
                rlast <= read_beat == read_length;
                rdata <= read_memory(read_address);
                rresp <= injected_error_word >= 0 && read_address ==
                    COMMAND_BASE + injected_error_word * 16 ? 2'b10 : 2'b00;
            end
            if (awvalid && awready) begin
                write_active <= 1;
                write_address <= awaddr;
                write_length <= awlen;
                write_id <= awid;
                write_beat <= 0;
            end
            if (wvalid && wready) begin
                if (wlast !== (write_beat == write_length))
                    $fatal(1, "Command clear/present WLAST mismatch");
                write_memory(write_address, wdata, wstrb);
                write_address <= write_address + 16;
                write_beat <= write_beat + 1;
                if (wlast) begin
                    write_active <= 0;
                    response_pending <= 1;
                    response_due <= cycle + 4;
                end
            end
            if (response_pending && cycle >= response_due) begin
                response_pending <= 0;
                bid <= write_id;
                bvalid <= 1;
            end
            if (bvalid && bready) bvalid <= 0;
        end
    end

    task automatic write_control(input [63:0] address, input [31:0] value);
        @(negedge control_clk);
        control_awaddr = address;
        control_awvalid = 1;
        do @(posedge control_clk); while (!control_awready);
        @(negedge control_clk);
        control_awvalid = 0;
        control_wdata = {96'd0, value} << (8 * address[3:0]);
        control_wstrb = 16'h000f << address[3:0];
        control_wvalid = 1;
        do @(posedge control_clk); while (!control_wready);
        @(negedge control_clk);
        control_wvalid = 0;
        control_bready = 1;
        do @(posedge control_clk); while (!control_bvalid);
        if (control_bresp != 0 || control_bid != 1)
            $fatal(1, "Command control write failed");
        @(negedge control_clk);
        control_bready = 0;
    endtask

    task automatic configure_control;
        write_control(CONTROL_BASE + 'ha0, 32'd2);
        write_control(CONTROL_BASE + 'hc0, COMMAND_BASE[31:0]);
        write_control(CONTROL_BASE + 'hd0, COMMAND_BASE[63:32]);
    endtask

    task automatic begin_buffer;
        for (integer word = 0; word < 64; word++) commands[word] = 0;
        words = 1;
        injected_error_word = -1;
        header_fault = 0;
    endtask

    task automatic append_command(input [31:0] kind, input [31:0] bytes,
                                   input [63:0] payload0, input [127:0] payload1);
        commands[words] = {payload0, bytes, kind};
        words++;
        if (bytes > 16) begin commands[words] = payload1; words++; end
    endtask

    task automatic append_end;
        append_command(0, 16, 0, 0);
    endtask

    task automatic finish_header;
        commands[0] = {32'd0, 32'(words * 16), 32'h00010009, 32'h47504342};
        case (header_fault)
            1: commands[0][31:0] = 32'h47504343;
            2: commands[0][63:32] = 32'h00010008;
            3: commands[0][95:64] = 32'd16;
            4: commands[0][95:64] = words * 16 + 16;
            5: commands[0][95:64] = words * 16 - 1;
        endcase
    endtask

    task automatic run_job(input integer expected_fault);
        finish_header();
        sequence_before = dut.done_seq;
        job_start_cycle = cycle;
        job_read_start = read_requests;
        write_control(CONTROL_BASE + 'he0, words * 16);
        write_control(CONTROL_BASE + 'h40, 1);
        while (dut.done_seq == sequence_before) @(negedge gpu_clk);
        repeat (3) @(negedge gpu_clk);
        if (dut.done_seq !== sequence_before + 32'd1 ||
            dut.render_busy !== 1'b0 ||
            dut.render_error !== (expected_fault != 0) ||
            (expected_fault == 0 && dut.render_fault_syndrome !== 28'd0) ||
            (expected_fault != 0 &&
             (dut.render_fault_syndrome[27] !== 1'b1 ||
              dut.render_fault_syndrome[26:23] !== 4'd2 ||
              dut.render_fault_syndrome[22:18] !== 5'(expected_fault))))
            $fatal(1, "Command job=%0d opcode=%h expected fault=%0d actual=%h state=%0d",
                   jobs, opcode_value, expected_fault, dut.render_fault_syndrome,
                   dut.render_state);
        last_job_reads = read_requests - job_read_start;
        last_job_cycles = cycle - job_start_cycle;
        total_job_cycles += last_job_cycles;
        signature = {signature[56:0], signature[63:57]} ^
            {32'(last_job_cycles), 32'(last_job_reads)} ^
            {32'd0, dut.hw_clear_color} ^ dut.cmd_vertex_addr ^
            dut.cmd_primitive_addr ^ {32'd0, dut.cmd_triangle_count} ^
            dut.cmd_present_addr ^ {36'd0, dut.render_fault_syndrome};
        jobs++;
    endtask

    function automatic [63:0] valid_payload0(input integer kind);
        case (kind)
            1: valid_payload0 = FRAME_BASE;
            2: valid_payload0 = {32'd0,CLEAR_COLOR};
            3: valid_payload0 = VERTEX_BASE;
            4: valid_payload0 = INDEX_BASE;
            5: valid_payload0 = {32'd9,32'd0};
            7: valid_payload0 = TEXTURE_BASE;
            8: valid_payload0 = PRESENT_BASE;
            default: valid_payload0 = 0;
        endcase
    endfunction

    function automatic [127:0] valid_payload1(input integer kind);
        case (kind)
            1,8: valid_payload1 = {32'd0,32'd64,32'd16,32'd16};
            3: valid_payload1 = {32'd0,32'd2,32'd17,32'd32};
            4: valid_payload1 = {64'd0,32'd5,32'd9};
            7: valid_payload1 = {32'd1,32'd7,32'd16,32'd3};
            default: valid_payload1 = 0;
        endcase
    endfunction

    task automatic known_command(input integer kind, input integer bytes);
        reg [63:0] payload0;
        reg [127:0] payload1;
        begin
            begin_buffer();
            payload0 = valid_payload0(kind);
            payload1 = valid_payload1(kind);
            fault_code = 9;
            if (kind == 8 && bytes == 32)
                append_command(1, 32, FRAME_BASE, {32'd0, 32'd64, 32'd16, 32'd16});
            append_command(kind, bytes, payload0, payload1);
            append_end();
            if (bytes == 16 && kind != 0 && kind != 2 && kind != 6) fault_code = 4;
            if (bytes == 32 && kind == 2) fault_code = 5;
            if (bytes == 32 && kind == 8) fault_code = 10;
            opcode_value = kind;
            run_job(fault_code);
            if (kind == 0 && last_job_reads != 2)
                $fatal(1, "END read a payload or following command size=%0d reads=%0d", bytes, last_job_reads);
            if (kind == 2 && bytes == 16 && dut.hw_clear_color !== CLEAR_COLOR)
                $fatal(1, "CLEAR_COLOR failed to commit");
            if (bytes == 32 && kind != 0 && kind != 2) begin
                case (kind)
                    1: if (!dut.cmd_framebuffer_valid || dut.target_base_addr != FRAME_BASE)
                           $fatal(1, "SET_FRAMEBUFFER failed to commit");
                    3: if (dut.cmd_vertex_addr != VERTEX_BASE || dut.cmd_vertex_count != 17 || dut.cmd_vertex_format != 2)
                           $fatal(1, "BIND_VERTEX_BUFFER failed to commit");
                    4: if (dut.cmd_primitive_addr != INDEX_BASE || dut.cmd_index_count != 9 || dut.cmd_index_format != 5)
                           $fatal(1, "BIND_INDEX_BUFFER failed to commit");
                    5: if (dut.cmd_triangle_count != 3) $fatal(1, "DRAW_INDEXED divide failed");
                    7: if (!dut.cmd_texture_valid || dut.cmd_texture_descriptor_addr != TEXTURE_BASE ||
                           dut.cmd_texture_descriptor_count != 3 || dut.cmd_texture_generation != 7)
                           $fatal(1, "BIND_TEXTURE_TABLE failed to commit");
                    8: if (!dut.cmd_present_valid || dut.cmd_present_addr != PRESENT_BASE)
                           $fatal(1, "SET_PRESENT_TARGET failed to commit");
                endcase
            end
        end
    endtask

    task automatic malformed_payload(input integer kind, input [63:0] payload0,
                                      input [127:0] payload1);
        begin_buffer();
        if (kind == 8)
            append_command(1, 32, FRAME_BASE, {32'd0,32'd64,32'd16,32'd16});
        append_command(kind, 32, payload0, payload1);
        append_end();
        opcode_value = kind;
        run_job(5);
        case (kind)
            1: if (dut.cmd_framebuffer_valid || dut.cmd_framebuffer_width != 0 ||
                   dut.cmd_framebuffer_height != 0 || dut.cmd_framebuffer_stride != 0)
                   $fatal(1, "Malformed framebuffer committed");
            3: if (dut.cmd_vertex_addr != 0 || dut.cmd_vertex_format != 0 || dut.cmd_vertex_count != 0)
                   $fatal(1, "Malformed vertex binding committed");
            4: if (dut.cmd_primitive_addr != 0 || dut.cmd_index_format != 0 || dut.cmd_index_count != 0)
                   $fatal(1, "Malformed index binding committed");
            7: if (dut.cmd_texture_valid || dut.cmd_texture_descriptor_addr != 0 ||
                   dut.cmd_texture_descriptor_count != 0 || dut.cmd_texture_generation != 0)
                   $fatal(1, "Malformed texture binding committed");
            8: if (dut.cmd_present_valid || dut.cmd_present_addr != 0 ||
                   dut.cmd_present_width != 0 || dut.cmd_present_height != 0 ||
                   dut.cmd_present_stride != 0)
                   $fatal(1, "Malformed present target committed");
        endcase
    endtask

    initial begin
        sizes[0]=0; sizes[1]=8; sizes[2]=15; sizes[3]=17; sizes[4]=31;
        sizes[5]=33; sizes[6]=64; sizes[7]=32'h10000010;
        sizes[8]=32'h80000010; sizes[9]=32'hfffffff0;
        for (integer word = 0; word < 64; word++) begin
            framebuffer[word] = {4{32'hfeedcafe}};
            presentbuffer[word] = {4{32'hdeadbeef}};
        end
        repeat (8) @(negedge control_clk);
        resetn = 1;
        repeat (12) @(negedge control_clk);
        configure_control();
        for (opcode=0; opcode<9; opcode++) begin
            known_command(opcode,16);
            known_command(opcode,32);
        end
        // Standard accepts the legacy vertex/index formats through the same
        // command transport. Fury's existing validator rejects those formats.
        begin_buffer();
        append_command(3,32,VERTEX_BASE,{32'd0,32'd1,32'd17,32'd16});
        append_end(); opcode_value=3; run_job(FURY_PROFILE ? 5 : 9);
        if (FURY_PROFILE == 0 && dut.cmd_vertex_format != 1)
            $fatal(1, "Standard legacy vertex format did not commit");
        begin_buffer();
        append_command(4,32,INDEX_BASE,{64'd0,32'd4,32'd9});
        append_end(); opcode_value=4; run_job(FURY_PROFILE ? 5 : 9);
        if (FURY_PROFILE == 0 && dut.cmd_index_format != 4)
            $fatal(1, "Standard legacy index format did not commit");
        for (high_bit=4; high_bit<32; high_bit++)
            for (opcode=0; opcode<9; opcode++)
                for (integer payload_case=0; payload_case<2; payload_case++) begin
                    begin_buffer();
                    opcode_value = (32'd1 << high_bit) | opcode;
                    if (opcode == 8 && payload_case)
                        append_command(1,32,FRAME_BASE,valid_payload1(1));
                    append_command(opcode_value,payload_case ? 32 : 16,
                                   valid_payload0(opcode),valid_payload1(opcode));
                    append_end();
                    run_job(payload_case ? 5 : 4);
                    if (dut.cmd_present_valid || dut.cmd_present_addr != 0 ||
                        dut.cmd_vertex_addr != 0 || dut.cmd_vertex_count != 0 ||
                        dut.cmd_vertex_format != 0 || dut.cmd_primitive_addr != 0 ||
                        dut.cmd_index_count != 0 || dut.cmd_index_format != 0 ||
                        dut.cmd_triangle_count != 0 || dut.cmd_texture_valid ||
                        dut.cmd_texture_descriptor_addr != 0 ||
                        dut.cmd_texture_descriptor_count != 0 ||
                        dut.cmd_texture_generation != 0 ||
                        (dut.cmd_framebuffer_valid !== (opcode == 8 && payload_case)))
                        $fatal(1, "Unknown high-bit opcode committed an architectural field");
                end
        for (opcode=9; opcode<16; opcode++) begin
            begin_buffer(); opcode_value=opcode;
            append_command(opcode,16,0,0); append_end(); run_job(4);
            begin_buffer();
            append_command(opcode,32,0,0); append_end(); run_job(5);
        end
        for (size_index=0; size_index<10; size_index++) begin
            begin_buffer(); opcode_value=32'hffffffff;
            append_command(opcode_value,sizes[size_index],CLEAR_COLOR,0);
            append_end(); run_job(3);
        end
        for (integer header_case=1; header_case<=5; header_case++) begin
            begin_buffer(); append_command(6,16,0,0); append_end(); header_fault=header_case;
            run_job(2);
            if (last_job_reads != 1) $fatal(1, "Invalid header fetched a command");
        end
        begin_buffer(); append_command(32'hffffffff,8,0,0); append_end();
        injected_error_word=0; run_job(2);
        if (last_job_reads != 1) $fatal(1, "Faulting header fetched a command");

        // Invalid first-word size outranks both unknown opcode and AXI error.
        begin_buffer(); opcode_value=32'h80000002;
        append_command(opcode_value,8,CLEAR_COLOR,0); append_end();
        injected_error_word=1; run_job(3);
        begin_buffer(); opcode_value=2;
        append_command(2,16,CLEAR_COLOR,0); append_end();
        injected_error_word=1; run_job(3);
        if (dut.hw_clear_color == CLEAR_COLOR) $fatal(1,"Faulting CLEAR_COLOR committed");
        begin_buffer(); opcode_value=1;
        append_command(1,32,FRAME_BASE,{32'd0,32'd64,32'd16,32'd16}); append_end();
        injected_error_word=2; run_job(5);
        if (dut.cmd_framebuffer_valid) $fatal(1,"Faulting second word committed");
        begin_buffer(); opcode_value=1;
        commands[words++]={FRAME_BASE,32'd32,32'd1};
        run_job(3);

        malformed_payload(1,FRAME_BASE,{32'd0,32'd64,32'd16,32'd0});
        malformed_payload(1,FRAME_BASE,{32'd0,32'd65,32'd16,32'd16});
        malformed_payload(1,FRAME_BASE,{32'd1,32'd64,32'd16,32'd16});
        malformed_payload(1,64'h8000000090000000,{32'd0,32'd64,32'd16,32'd16});
        malformed_payload(3,VERTEX_BASE,{32'd0,32'd2,32'd17,32'd16});
        malformed_payload(3,VERTEX_BASE,{32'd0,32'd1,32'd17,32'd32});
        malformed_payload(4,INDEX_BASE,{64'd0,32'(FURY_PROFILE ? 4 : 6),32'd9});
        malformed_payload(7,TEXTURE_BASE,{32'd1,32'd7,32'd16,32'd0});
        malformed_payload(7,TEXTURE_BASE,{32'd1,32'd7,32'd32,32'd3});
        malformed_payload(7,TEXTURE_BASE,{32'd1,32'd0,32'd16,32'd3});
        malformed_payload(7,TEXTURE_BASE+1,{32'd1,32'd7,32'd16,32'd3});
        malformed_payload(8,PRESENT_BASE,{32'd0,32'd64,32'd17,32'd16});
        malformed_payload(8,PRESENT_BASE+1,{32'd0,32'd64,32'd16,32'd16});

        // Reset with an AXI command-fetch address stalled and restart through
        // the control interface. Both AXI endpoints reset together.
        begin_buffer(); append_command(6,16,0,0); append_end(); finish_header();
        write_control(CONTROL_BASE+'he0,words*16);
        write_control(CONTROL_BASE+'h40,1);
        while (!arvalid) @(negedge gpu_clk);
        hold_memory=1;
        repeat(6) @(negedge gpu_clk);
        resetn=0;
        repeat(8) @(negedge control_clk);
        resetn=1; hold_memory=0;
        repeat(12) @(negedge control_clk);
        configure_control();
        known_command(6,16);

        // An identity-transformed triangle lies wholly outside the right
        // clip plane. This completes geometry, clear and present while the
        // complete 16x16 output has an independent constant-color reference.
        vertices[0] = {32'd0,32'd0,-32'sd32768,32'd131072};
        vertices[1] = {32'd0,32'd0,32'hffffffff,32'd0};
        vertices[2] = {32'd0,32'd0,32'd0,32'd131072};
        vertices[3] = {32'd0,32'd0,32'hffffffff,32'd0};
        vertices[4] = {32'd0,32'd0,32'd32768,32'd131072};
        vertices[5] = {32'd0,32'd0,32'hffffffff,32'd0};
        draws[0] = {32'd0,32'd0,32'd3,32'd0};
        draws[1] = {32'd0,32'd0,32'd0,32'd65536};
        draws[2] = {32'd0,32'd0,32'd65536,32'd0};
        draws[3] = {32'd0,32'd65536,32'd0,32'd0};
        draws[4] = {32'd65536,32'd0,32'd0,32'd0};
        draws[5] = {32'd16,32'd16,32'd0,32'd0};
        draws[6] = {64'd0,32'd65536,32'd0};
        begin_buffer();
        append_command(1,32,FRAME_BASE,{32'd0,32'd64,32'd16,32'd16});
        append_command(3,32,VERTEX_BASE,{32'd0,32'd2,32'd3,32'd32});
        append_command(4,32,INDEX_BASE,{64'd0,32'd5,32'd1});
        append_command(2,16,CLEAR_COLOR,0);
        append_command(7,32,TEXTURE_BASE,{32'd1,32'd7,32'd16,32'd3});
        append_command(5,32,{32'd3,32'd0},0);
        append_command(6,32,64'h0123456789abcdef,128'hfedcba9876543210);
        append_command(8,32,PRESENT_BASE,{32'd0,32'd64,32'd16,32'd16});
        append_end();
        opcode_value=0; run_job(0);
        for (integer word=0;word<64;word++)
            if (framebuffer[word] !== {4{CLEAR_COLOR}} ||
                presentbuffer[word] !== {4{CLEAR_COLOR}})
                $fatal(1,"Command clear/present frame mismatch at word%0d",word);
        known_command(2,16);
        if (ar_stalls==0 || response_gaps==0) $fatal(1,"AXI AR stalls/response gaps were not exercised");
        $display("PASS command AXI decode profile=%0d jobs=%0d cycles=%0d reads=%0d ARstalls=%0d Rstalls=%0d Rgaps=%0d signature=%h all9opcodes16/32 highbits4..31 payloads faults reset clear-present",
                 FURY_PROFILE,jobs,total_job_cycles,read_requests,ar_stalls,r_stalls,response_gaps,signature);
        $finish;
    end
endmodule
