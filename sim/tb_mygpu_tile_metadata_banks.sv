`timescale 1ns / 1ps

module tb_mygpu_tile_metadata_banks #(
    parameter integer ADDR_WIDTH = 13,
    parameter integer STORAGE_ADDR_WIDTH = 13,
    parameter integer REGISTER_INPUTS = 0
);
    localparam integer ADDRESS_COUNT = 1 << ADDR_WIDTH;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg [ADDR_WIDTH-1:0] read_addr = 0;
    reg producer_resetn = 1'b0;
    reg command_valid = 1'b0;
    reg [ADDR_WIDTH-1:0] command_addr = 0;
    reg [3:0] command_mask = 0;
    reg [127:0] command_data = 0;
    reg [ADDR_WIDTH-1:0] queued_addr = 0;
    reg [3:0] queued_mask = 0;
    reg [127:0] queued_data = 0;
    wire [127:0] read_data;

    // The store has no reset or input handshake. Model its existing caller's
    // registered tuple, including retirement of a queued write on reset.
    always @(posedge clk) begin
        queued_addr <= command_addr;
        queued_data <= command_data;
        queued_mask <= producer_resetn && command_valid ? command_mask : 0;
    end

    mygpu_tile_metadata_store #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .STORAGE_ADDR_WIDTH(STORAGE_ADDR_WIDTH)
`ifndef LEGACY_METADATA_STORE
        , .REGISTER_INPUTS(REGISTER_INPUTS)
`endif
    ) dut (
        .clk(clk),
        .read_addr(read_addr),
        .count_rdata(read_data[127:96]),
        .offset_rdata(read_data[95:64]),
        .tail_rdata(read_data[63:32]),
        .cursor_rdata(read_data[31:0]),
        .write_addr(queued_addr),
        .count_we(queued_mask[3]),
        .count_wdata(queued_data[127:96]),
        .offset_we(queued_mask[2]),
        .offset_wdata(queued_data[95:64]),
        .tail_we(queued_mask[1]),
        .tail_wdata(queued_data[63:32]),
        .cursor_we(queued_mask[0]),
        .cursor_wdata(queued_data[31:0])
    );

    reg [127:0] shadow [0:ADDRESS_COUNT-1];
    reg [3:0] known [0:ADDRESS_COUNT-1];
    reg [127:0] expected_data [0:2];
    reg [3:0] expected_known [0:2];
    reg [ADDR_WIDTH-1:0] modeled_read_addr = 0;
    reg [ADDR_WIDTH-1:0] modeled_write_addr = 0;
    reg [3:0] modeled_write_mask = 0;
    reg [127:0] modeled_write_data = 0;
    wire [ADDR_WIDTH-1:0] retiring_addr =
        REGISTER_INPUTS != 0 ? modeled_write_addr : queued_addr;
    wire [3:0] retiring_mask =
        REGISTER_INPUTS != 0 ? modeled_write_mask : queued_mask;
    wire [127:0] retiring_data =
        REGISTER_INPUTS != 0 ? modeled_write_data : queued_data;
    wire [ADDR_WIDTH-1:0] sampled_read_addr =
        REGISTER_INPUTS != 0 ? modeled_read_addr : read_addr;
    reg [31:0] random_state = 32'h592e_071b;
    reg [63:0] signature = 64'h1b92_77d0_4a51_c683;
    reg [15:0] masks_seen = 0;
    integer cycles = 0;
    integer read_checks = 0;
    integer field_checks = 0;
    integer writes = 0;
    integer collisions = 0;
    integer bank_switches = 0;
    integer last_write_bank = -1;
    integer reset_retirements = 0;
    integer stalled_cycles = 0;
    integer boundary_addresses [0:19];
    integer boundary_count = 0;
    integer field_index;
    integer pipeline_index;
    integer i;
    integer j;
    integer mask_index;
    integer random_read;
    integer random_write;
    reg [127:0] value;

    function automatic [31:0] next_random(input [31:0] state);
        reg [31:0] result;
        begin
            result = state ^ (state << 13);
            result = result ^ (result >> 17);
            next_random = result ^ (result << 5);
        end
    endfunction

    function automatic [127:0] pattern(input integer address, input integer epoch);
        reg [31:0] base;
        begin
            base = 32'h13d0_a057 ^ (address * 32'h0101_094d) ^
                   (epoch * 32'h20b7_13c9);
            pattern = {base, base ^ 32'h9696_c3c3,
                       ~base, base + 32'h48a2_591b};
        end
    endfunction

    task automatic add_boundary(input integer address);
        integer index;
        reg duplicate;
        begin
            duplicate = 0;
            for (index = 0; index < boundary_count; index = index + 1)
                if (boundary_addresses[index] == address) duplicate = 1;
            if (address < ADDRESS_COUNT && !duplicate) begin
                boundary_addresses[boundary_count] = address;
                boundary_count = boundary_count + 1;
            end
        end
    endtask

    task automatic drive_cycle(
        input integer read_index,
        input integer write_index,
        input [3:0] write_mask,
        input [127:0] write_value,
        input producer_running,
        input tuple_valid
    );
        begin
            @(negedge clk);
            read_addr = read_index;
            command_addr = write_index;
            command_mask = write_mask;
            command_data = write_value;
            producer_resetn = producer_running;
            command_valid = tuple_valid;
        end
    endtask

    // This oracle observes only the public store interface. Reads sample the
    // old memory value on the same edge as a retiring masked write, then take
    // three rising edges to reach the outputs. Registered-input mode models
    // the extra address/tuple edge before sampling memory, including writes
    // that retire between interface acceptance and the physical RAM read.
    always @(posedge clk) begin
        cycles = cycles + 1;
        for (pipeline_index = 2; pipeline_index > 0;
             pipeline_index = pipeline_index - 1) begin
            expected_data[pipeline_index] = expected_data[pipeline_index-1];
            expected_known[pipeline_index] = expected_known[pipeline_index-1];
        end
        expected_data[0] = shadow[sampled_read_addr];
        expected_known[0] = known[sampled_read_addr];
        masks_seen[queued_mask] = 1'b1;
        if (retiring_mask != 0) begin
            writes = writes + 1;
            if (retiring_addr == sampled_read_addr) collisions = collisions + 1;
            if (!producer_resetn) reset_retirements = reset_retirements + 1;
            if (last_write_bank >= 0 && last_write_bank != (retiring_addr >> 10))
                bank_switches = bank_switches + 1;
            last_write_bank = retiring_addr >> 10;
        end
        if (producer_resetn && !command_valid) stalled_cycles = stalled_cycles + 1;
        for (field_index = 0; field_index < 4; field_index = field_index + 1) begin
            if (retiring_mask[field_index]) begin
                shadow[retiring_addr][field_index*32 +: 32] =
                    retiring_data[field_index*32 +: 32];
                known[retiring_addr][field_index] = 1'b1;
            end
        end
        modeled_read_addr <= read_addr;
        modeled_write_addr <= queued_addr;
        modeled_write_mask <= queued_mask;
        modeled_write_data <= queued_data;
        #1;
        if (cycles > 3) begin
            for (field_index = 0; field_index < 4; field_index = field_index + 1) begin
                if (expected_known[2][field_index]) begin
                    if (read_data[field_index*32 +: 32] !==
                        expected_data[2][field_index*32 +: 32])
                        $fatal(1, "FAIL metadata interface latency/read-first addr=%0d storage=%0d registered=%0d cycle=%0d field=%0d got=%08x expected=%08x",
                            ADDR_WIDTH, STORAGE_ADDR_WIDTH, REGISTER_INPUTS, cycles, field_index,
                            read_data[field_index*32 +: 32],
                            expected_data[2][field_index*32 +: 32]);
                    field_checks = field_checks + 1;
                end
            end
            if (expected_known[2] == 4'hf) begin
                read_checks = read_checks + 1;
                signature = {signature[62:0], signature[63]} ^
                            read_data[127:64] ^ read_data[63:0];
            end
        end
    end

    initial begin
        for (i = 0; i < ADDRESS_COUNT; i = i + 1) begin
            known[i] = 0;
            shadow[i] = 0;
        end
        for (i = 0; i < 3; i = i + 1) begin
            expected_known[i] = 0;
            expected_data[i] = 0;
        end
        add_boundary(0); add_boundary(1); add_boundary(15); add_boundary(16);
        add_boundary(31); add_boundary(32); add_boundary(63); add_boundary(64);
        add_boundary(1023); add_boundary(1024); add_boundary(2047);
        add_boundary(2048); add_boundary(4095); add_boundary(4096);
        add_boundary(5699); add_boundary(8191); add_boundary(ADDRESS_COUNT-1);

        // Initialize and read every publicly addressable entry, including all
        // production banks. Extra storage padding is not addressable by ports.
        for (i = 0; i < ADDRESS_COUNT; i = i + 1)
            drive_cycle(i, i, 4'hf, pattern(i, 0), 1, 1);
        repeat (5) drive_cycle(0, 0, 0, 0, 1, 0);
        for (i = 0; i < ADDRESS_COUNT; i = i + 1)
            drive_cycle(i, ADDRESS_COUNT-1-i, 0, pattern(i, 1), 1, 0);

        // Every write mask at every boundary, with same-address read-first
        // collisions and consecutive field/address changes between tuples.
        for (mask_index = 0; mask_index < 16; mask_index = mask_index + 1) begin
            for (j = 0; j < boundary_count; j = j + 1) begin
                i = boundary_addresses[j];
                drive_cycle(i, i, mask_index, pattern(i, mask_index+2), 1, 1);
                drive_cycle(i, i, mask_index, ~pattern(i, mask_index+2), 1, 1);
            end
        end

        // Switch nonadjacent banks every clock and insert idle tuple slots.
        for (i = 0; i < 160; i = i + 1) begin
            random_read = boundary_addresses[i % boundary_count];
            random_write = boundary_addresses[boundary_count-1-(i % boundary_count)];
            drive_cycle(random_read, random_write, i, pattern(i, 20), 1, (i % 5) != 0);
        end

        // Reset belongs to the caller. The old queued tuple retires on the
        // first reset edge, and new commands cannot write until reset releases.
        drive_cycle(ADDRESS_COUNT-1, ADDRESS_COUNT-1, 4'hf,
                    pattern(ADDRESS_COUNT-1, 30), 1, 1);
        repeat (3) drive_cycle(ADDRESS_COUNT-1, 0, 4'hf, 128'hbad0, 0, 1);
        repeat (5) drive_cycle(ADDRESS_COUNT-1, 0, 4'hf, 128'hbad1, 1, 0);

        for (i = 0; i < 4000; i = i + 1) begin
            random_state = next_random(random_state);
            random_read = random_state % ADDRESS_COUNT;
            random_state = next_random(random_state);
            random_write = random_state % ADDRESS_COUNT;
            random_state = next_random(random_state);
            value = pattern(random_write, i+40);
            drive_cycle(random_read, random_write, random_state[3:0], value,
                        (i % 97) != 0, (i % 7) != 0);
        end
        repeat (8) drive_cycle(ADDRESS_COUNT-1, 0, 0, 0, 1, 0);
        @(posedge clk); #2;
        if (masks_seen !== 16'hffff || reset_retirements == 0 || collisions < 16 ||
            stalled_cycles < 100 || read_checks < ADDRESS_COUNT ||
            (ADDR_WIDTH > 10 && bank_switches < 100))
            $fatal(1, "FAIL metadata coverage masks=%04x reset=%0d collisions=%0d stalls=%0d reads=%0d switches=%0d",
                masks_seen, reset_retirements, collisions, stalled_cycles,
                read_checks, bank_switches);
        $display("PASS metadata bank interface addr=%0d storage=%0d registered=%0d cycles=%0d reads=%0d fields=%0d writes=%0d collisions=%0d switches=%0d reset_retire=%0d stalls=%0d signature=%016x",
            ADDR_WIDTH, STORAGE_ADDR_WIDTH, REGISTER_INPUTS, cycles, read_checks, field_checks,
            writes, collisions, bank_switches, reset_retirements, stalled_cycles,
            signature);
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "FAIL metadata bank interface watchdog");
    end
endmodule
