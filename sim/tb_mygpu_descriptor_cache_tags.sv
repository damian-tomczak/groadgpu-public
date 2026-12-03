`timescale 1ns / 1ps

module tb_mygpu_descriptor_cache_tags;
    reg clk = 0, resetn = 0, flush = 0, write_valid = 0;
    always #1.25 clk = ~clk;
    reg [11:0] lookup_index = 0, write_index = 0;
    reg [127:0] write_data = 0;
    wire lookup_hit, lookup_valid;
    wire [11:0] lookup_tag;
    wire [127:0] lookup_data;
    mygpu_texture_descriptor_cache dut (
        .clk(clk), .resetn(resetn), .flush(flush),
        .lookup_index(lookup_index), .lookup_hit(lookup_hit),
        .lookup_valid(lookup_valid), .lookup_tag(lookup_tag),
        .lookup_data(lookup_data), .write_valid(write_valid),
        .write_index(write_index), .write_data(write_data)
    );

    reg valid[0:15];
    reg [11:0] tags[0:15];
    reg [127:0] data[0:15];
    reg pending = 0;
    reg [11:0] pending_index;
    reg [127:0] pending_data;
    integer checks = 0, commits = 0, cancelled = 0;
    integer serial = 0;

    function automatic [127:0] payload(input [11:0] index, input integer generation);
        payload = {32'hd35ca000 | {20'd0, index}, 32'(generation),
                   32'h5a5a0000 ^ {20'd0, index}, ~32'(generation)};
    endfunction

    // Reference the external pipelined write contract, not DUT internals.
    always @(posedge clk) begin
        if (!resetn || flush) begin
            for (integer i = 0; i < 16; i++) valid[i] = 0;
            if (pending) cancelled++;
            pending = 0;
        end else begin
            if (pending) begin
                valid[pending_index[3:0]] = 1;
                tags[pending_index[3:0]] = pending_index;
                data[pending_index[3:0]] = pending_data;
                commits++;
            end
            pending = write_valid;
            pending_index = write_index;
            pending_data = write_data;
        end
    end

    task automatic check_lookup;
        reg expected_hit;
        integer slot;
        begin
            slot = lookup_index[3:0];
            expected_hit = valid[slot] && tags[slot] == lookup_index;
            if (lookup_valid !== valid[slot] || lookup_hit !== expected_hit)
                $fatal(1, "cache decision index=%h valid=%b/%b hit=%b/%b",
                       lookup_index, lookup_valid, valid[slot], lookup_hit, expected_hit);
            // A miss still exposes the resident entry's tag and payload.
            if (valid[slot] && (lookup_tag !== tags[slot] || lookup_data !== data[slot]))
                $fatal(1, "cache tag/data index=%h tag=%h/%h data=%h/%h",
                       lookup_index, lookup_tag, tags[slot], lookup_data, data[slot]);
            checks++;
        end
    endtask

    task automatic cycle(input bit wr, input [11:0] index, input integer generation,
                         input [11:0] lookup, input bit invalidate, input bit rst_n);
        begin
            @(negedge clk);
            write_valid = wr;
            write_index = index;
            write_data = payload(index, generation);
            lookup_index = lookup;
            flush = invalidate;
            resetn = rst_n;
            #0.1; check_lookup();
            @(posedge clk);
            #0.1; check_lookup();
        end
    endtask

    task automatic lookup(input [11:0] index);
        begin
            @(negedge clk);
            write_valid = 0;
            lookup_index = index;
            #0.1; check_lookup();
        end
    endtask

    task automatic replace_entry(input [11:0] index);
        begin
            serial++;
            cycle(1, index, serial, index, 0, 1);
            // Inactive input changes must not retag or alter the pending write.
            cycle(0, ~index, serial + 10000, index, 0, 1);
        end
    endtask

    task automatic collide(input [11:0] first, input [11:0] second);
        begin
            replace_entry(first);
            lookup(first);
            replace_entry(second);
            lookup(first);
            lookup(second);
            replace_entry(first);
            lookup(second);
            lookup(first);
        end
    endtask

    initial begin
        repeat (3) @(negedge clk);
        cycle(0, 0, 0, 0, 0, 1);
        collide(0, 16);
        collide(1, 17);
        collide(2, 34);
        collide(12'h00f, 12'hfff);
        collide(12'h000, 12'h800);

        // Fill all slots at every upper-tag value, then revisit every resident
        // and its same-slot alias. This covers all twelve tag bits.
        for (integer group = 0; group < 256; group++) begin
            for (integer slot = 0; slot < 16; slot++)
                cycle(1, 12'(group * 16 + slot), group,
                      12'(group * 16 + slot), 0, 1);
            cycle(0, 12'hfff, -1, 12'(group * 16 + 15), 0, 1);
            for (integer slot = 0; slot < 16; slot++) begin
                lookup(12'(group * 16 + slot));
                lookup(12'((group ^ 1) * 16 + slot));
            end
        end

        // Consecutive replacements of the same slot, including same-tag data
        // updates, must expose either the old pair or the new pair, never a mix.
        for (integer i = 0; i < 64; i++)
            cycle(1, i[0] ? 12'd16 : 12'd0, i, 0, 0, 1);
        cycle(0, 12'habc, -1, 16, 0, 1);
        cycle(1, 16, 100, 16, 0, 1);
        cycle(1, 16, 101, 16, 0, 1);
        cycle(0, 0, -1, 16, 0, 1);

        // Cancel an already sampled write while also rejecting a new command.
        cycle(1, 0, 200, 0, 0, 1);
        cycle(1, 16, 201, 0, 1, 1);
        cycle(0, 0, -1, 16, 0, 1);
        cycle(0, 0, -1, 0, 0, 1);
        replace_entry(16);
        cycle(1, 0, 300, 0, 0, 1);
        cycle(1, 16, 301, 0, 0, 0);
        cycle(0, 0, -1, 16, 0, 1);
        cycle(0, 0, -1, 0, 0, 1);
        collide(0, 16);
        if (cancelled != 2) $fatal(1, "expected two cancelled writes, got %0d", cancelled);
        $display("PASS descriptor cache full tags: 4096 indices, checks=%0d commits=%0d cancelled=%0d",
                 checks, commits, cancelled);
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "descriptor tag test timeout");
    end
endmodule
