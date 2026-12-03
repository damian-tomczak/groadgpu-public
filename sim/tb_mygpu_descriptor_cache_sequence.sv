`timescale 1ns / 1ps

module tb_mygpu_descriptor_cache_sequence;
    reg clk=0, resetn=0, flush=0, write_valid=0;
    always #1.25 clk=~clk;
    reg [11:0] lookup_index=0, write_index=0;
    reg [127:0] write_data=0;
    wire hit;
    wire [127:0] data;
    wire [11:0] observed_tag;
    wire observed_valid;
    reg [11:0] slots[0:5380];
    reg [127:0] descriptors[0:34];
    integer tags[0:15];
    integer hits=0, misses=0;
    mygpu_texture_descriptor_cache dut (
        .clk(clk), .resetn(resetn), .flush(flush), .lookup_index(lookup_index),
        .lookup_hit(hit), .lookup_data(data), .write_valid(write_valid),
        .lookup_tag(observed_tag), .lookup_valid(observed_valid),
        .write_index(write_index), .write_data(write_data)
    );
    initial begin
        $readmemh("full-slots.mem",slots);
        $readmemh("captured-descriptors.mem",descriptors);
        for(integer j=0;j<16;j++) tags[j]=-1;
        repeat(4) @(negedge clk); resetn=1;
        for(integer i=0;i<5381;i++) begin
            @(negedge clk); lookup_index=slots[i];
            #0.1;
            if(hit !== (tags[slots[i]%16]==slots[i]))
                $fatal(1,"cache tag mismatch triangle=%0d slot=%0d hit=%b",i,slots[i],hit);
            if(observed_valid !== (tags[slots[i]%16]>=0) ||
               (observed_valid && observed_tag!==12'(tags[slots[i]%16])))
                $fatal(1,"passive cache tag/valid tap mismatch triangle=%0d",i);
            if(observed_valid && data!==descriptors[tags[slots[i]%16]])
                $fatal(1,"resident tag/data mismatch triangle=%0d lookup=%0d tag=%0d",
                       i,slots[i],observed_tag);
            if(hit) begin
                hits++;
                if(data!==descriptors[slots[i]])
                    $fatal(1,"cache data mismatch triangle=%0d slot=%0d",i,slots[i]);
            end else begin
                misses++;
                repeat(1+i%11) @(negedge clk);
                write_valid=1; write_index=slots[i]; write_data=descriptors[slots[i]];
                @(negedge clk); write_valid=0;
                // Inactive payload changes must not retag the pending write.
                write_index=12'hfff; write_data='x;
                @(negedge clk); #0.1;
                if(hit!==1 || data!==descriptors[slots[i]])
                    $fatal(1,"cache refill mismatch triangle=%0d slot=%0d",i,slots[i]);
                tags[slots[i]%16]=slots[i];
            end
        end
        if(hits!=5348 || misses!=33) $fatal(1,"unexpected full-sequence hit/miss counts %0d/%0d",hits,misses);
        // Flush must cancel an in-flight refill, including aliasing tags.
        @(negedge clk); write_valid=1; write_index=0; write_data=descriptors[0];
        @(negedge clk); write_valid=0; flush=1;
        @(negedge clk); flush=0; lookup_index=0;
        #0.1; if(hit!==0) $fatal(1,"flush did not cancel pending refill");
        $display("PASS full descriptor cache sequence: triangles=5381 hits=%0d misses=%0d flush=PASS",hits,misses);
        $finish;
    end
endmodule
