`timescale 1ns / 1ps

module tb_mygpu_texture_binding #(
    parameter integer RANDOM_SEED = 1,
    parameter integer INJECT_FAULT = 0
);
    `include "texture_binding_ref.svh"
    reg gpu_clk=0, tmu_clk=0, resetn=0;
    always #1.25 gpu_clk=~gpu_clk;
    initial begin
        #0.417;
        forever #1.041667 tmu_clk=~tmu_clk;
    end
    reg descriptor_valid=0, req_valid=0;
    reg [127:0] descriptor=0;
    reg [3:0] mask=0;
    reg signed [31:0] u[0:3], v[0:3];
    wire descriptor_ready, req_ready, rsp_valid, rsp_error;
    wire [31:0] texel[0:3];
    wire mem_req, mem_ready;
    wire [63:0] mem_addr;
    reg mem_valid=0, memory_busy=0;
    reg [127:0] mem_data=0;
    reg [63:0] memory_addr;
    reg [31:0] rng=32'h12345678;
    integer cycle=0, due=0, fault=INJECT_FAULT, seed=RANDOM_SEED;
    wire mem_grant=mem_req && !memory_busy && rng[3:0]==0;
    integer memory_requests[0:3], request_stalls=0, descriptor_stalls=0;
    integer descriptor_while_pending=0, max_pending=0;
    integer submitted=0, completed=0, tmu_accepted=0, tmu_completed=0;
    integer current_texture=-1, current_triangle=-1;
    bit current_linear;
    reg [127:0] current_descriptor;
    reg [31:0] expected[0:1023][0:3];
    reg [259:0] expected_request[0:1023];
    reg [127:0] expected_descriptor[0:1023];
    integer triangle[0:1023], texture_id[0:1023];
    reg [127:0] desc_queue[0:127];
    integer desc_tail=0, desc_head=0;
    integer seen_masks[0:15], linear_count=0;
    integer driver_triangle=0;

    mygpu_texture_clock_bridge #(.FURY_PROFILE(1)) dut (
        .gpu_clk(gpu_clk), .gpu_resetn(resetn), .tmu_clk(tmu_clk), .tmu_resetn(resetn),
        .flush(1'b0), .texture_descriptor(descriptor),
        .descriptor_valid(descriptor_valid), .descriptor_ready(descriptor_ready),
        .req_valid(req_valid), .req_ready(req_ready), .req_mask(mask),
        .req_u0(u[0]), .req_v0(v[0]), .req_u1(u[1]), .req_v1(v[1]),
        .req_u2(u[2]), .req_v2(v[2]), .req_u3(u[3]), .req_v3(v[3]),
        .rsp_valid(rsp_valid), .rsp_error(rsp_error),
        .rsp_texel0(texel[0]), .rsp_texel1(texel[1]),
        .rsp_texel2(texel[2]), .rsp_texel3(texel[3]),
        .mem_read_req(mem_req), .mem_read_addr(mem_addr), .mem_read_grant(mem_grant),
        .mem_read_rvalid(mem_valid), .mem_read_rready(mem_ready),
        .mem_read_rresp(2'b00), .mem_read_rdata(mem_data)
    );

    // This memory depends only on the accepted physical address. Changing
    // the input descriptor must never retroactively change pending reads.
    always @(posedge gpu_clk) if (resetn) begin
        cycle=cycle+1;
        rng <= {rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
        if (mem_grant) begin
            if (binding_resource(mem_addr)<0) $fatal(1,"unknown memory resource %h",mem_addr);
            memory_requests[binding_resource(mem_addr)]++;
            memory_addr <= mem_addr;
            memory_busy <= 1;
            due=cycle+7+rng[10:4];
        end
        if (memory_busy && !mem_valid && cycle>=due) begin
            if (fault==2)
                mem_data <= {binding_memory_word(memory_addr+8),
                    binding_memory_word(memory_addr+4),binding_memory_word(memory_addr),
                    binding_memory_word(memory_addr+12)};
            else mem_data <= binding_memory_line(fault==1 ?
                binding_base(binding_resource(memory_addr)^1)+
                    (memory_addr-binding_base(binding_resource(memory_addr))) : memory_addr);
            mem_valid <= 1;
        end
        if (mem_valid && mem_ready) begin mem_valid<=0; memory_busy<=0; end
        if (cycle>400000) $fatal(1,"binding timeout submitted=%0d tmu=%0d rsp=%0d",submitted,tmu_accepted,completed);

        if (descriptor_valid && !descriptor_ready) descriptor_stalls++;
        if (req_valid && !req_ready) request_stalls++;
        if (descriptor_valid && descriptor_ready) begin
            if (desc_tail>=128) $fatal(1,"descriptor scoreboard overflow");
            current_descriptor=descriptor;
            current_texture=binding_resource(descriptor[63:0]);
            current_linear=descriptor[107];
            current_triangle=driver_triangle;
            desc_queue[desc_tail++]=descriptor;
            if (submitted>completed) descriptor_while_pending++;
        end
        if (req_valid && req_ready) begin
            if (current_texture<0 || submitted>=1024) $fatal(1,"sample without fixture descriptor");
            expected_descriptor[submitted]=current_descriptor;
            expected_request[submitted]={mask,u[0],v[0],u[1],v[1],u[2],v[2],u[3],v[3]};
            triangle[submitted]=current_triangle;
            texture_id[submitted]=current_texture;
            for (integer p=0;p<4;p++)
                expected[submitted][p]=mask[p] ? binding_sample(current_texture,u[p],v[p],current_linear) : 0;
            seen_masks[mask]++;
            if (current_linear) linear_count++;
            submitted++;
            if (submitted-completed>max_pending) max_pending=submitted-completed;
        end
        if (rsp_valid) begin
            if (rsp_error || completed>=submitted) $fatal(1,"unexpected binding response");
            for (integer p=0;p<4;p++)
                if (texel[p] !== expected[completed][p])
                    $fatal(1,"binding texel mismatch request=%0d triangle=%0d texture=%0d pixel=%0d got=%h expected=%h",
                        completed,triangle[completed],texture_id[completed],p,texel[p],expected[completed][p]);
            completed++;
        end
    end

    // These are observation points, not inputs to the reference model.
    // Check tokens on both sides of the CDC, before checking sampled data.
    always @(posedge tmu_clk) if (resetn) begin
        if (dut.descriptor_update_tmu) begin
            if (desc_head>=desc_tail || dut.active_texture_descriptor !== desc_queue[desc_head] ||
                dut.active_texture_data_base !==
                    desc_queue[desc_head][31:0]+(desc_queue[desc_head][127] ? 32'd1024 : 32'd0))
                $fatal(1,"binding descriptor commit mismatch token=%0d",desc_head);
            desc_head++;
        end
        if (dut.cache_request_valid && dut.cache_req_ready) begin
            if (tmu_accepted>=submitted ||
                dut.active_texture_descriptor !== expected_descriptor[tmu_accepted] ||
                dut.fury_profile.texture_cache.texture_base_addr_q !==
                    expected_descriptor[tmu_accepted][31:0]+(expected_descriptor[tmu_accepted][127] ? 32'd1024 : 32'd0) ||
                dut.cache_request_data !== expected_request[tmu_accepted])
                $fatal(1,"binding CDC association mismatch request=%0d triangle=%0d",tmu_accepted,triangle[tmu_accepted]);
            tmu_accepted++;
        end
        if (dut.cache_rsp_valid) begin
            if (tmu_completed>=tmu_accepted || dut.cache_rsp_error) $fatal(1,"unexpected local TMU response");
            if ({dut.cache_rsp_texel3,dut.cache_rsp_texel2,dut.cache_rsp_texel1,dut.cache_rsp_texel0} !==
                {expected[tmu_completed][3],expected[tmu_completed][2],expected[tmu_completed][1],expected[tmu_completed][0]})
                $fatal(1,"binding local TMU mismatch request=%0d triangle=%0d texture=%0d got=%h/%h/%h/%h expected=%h/%h/%h/%h",
                    tmu_completed,triangle[tmu_completed],texture_id[tmu_completed],
                    dut.cache_rsp_texel0,dut.cache_rsp_texel1,dut.cache_rsp_texel2,dut.cache_rsp_texel3,
                    expected[tmu_completed][0],expected[tmu_completed][1],expected[tmu_completed][2],expected[tmu_completed][3]);
            tmu_completed++;
        end
    end

    task bind_texture(input integer id, tri_id, input bit linear_filter);
        @(negedge gpu_clk);
        driver_triangle=tri_id;
        descriptor=binding_descriptor(id,linear_filter);
        descriptor_valid=1;
        do @(posedge gpu_clk); while (!descriptor_ready);
        @(negedge gpu_clk);
        descriptor_valid=0;
    endtask

    task sample_quad(input integer serial, input bit hot);
        @(negedge gpu_clk);
        mask=hot ? 15 : serial%15+1;
        for (integer p=0;p<4;p++) begin
            u[p]=(hot ? 3 : (serial*3+p*5)%16)*2048+512;
            v[p]=(hot ? 5 : (serial*7+p*3)%16)*2048+1536;
            if (!hot && serial%3==0) u[p]=u[p]-32768;
            if (!hot && serial%4==0) v[p]=v[p]+32768;
        end
        req_valid=1;
        do @(posedge gpu_clk); while (!req_ready);
        @(negedge gpu_clk);
        req_valid=0;
    endtask

    initial begin
        if ($value$plusargs("SEED=%d",seed)) begin end
        if ($value$plusargs("FAULT=%d",fault)) begin end
        rng=seed ? seed : 1;
        for (integer i=0;i<16;i++) seen_masks[i]=0;
        for (integer i=0;i<4;i++) memory_requests[i]=0;
        repeat(6) @(negedge gpu_clk);
        resetn=1;
        // No flush between binds, including repeated binds to the same image.
        for (integer batch=0;batch<36;batch++) begin
            bind_texture((batch>=18 ? 2 : 0)+(batch%3==1 ? 1 : 0), batch, batch%4>=2);
            for (integer q=0;q<12;q++) sample_quad(batch*12+q,q>=8);
        end
        wait(completed==submitted);
        repeat(80) @(negedge gpu_clk);
        if (tmu_accepted!=submitted || tmu_completed!=submitted || desc_head!=desc_tail ||
            descriptor_while_pending<10 || max_pending<4 || !request_stalls ||
            !memory_requests[0] || !memory_requests[1] || !linear_count)
            $fatal(1,"binding coverage pending=%0d max=%0d stalls=%0d reads=%0d/%0d",descriptor_while_pending,max_pending,request_stalls,memory_requests[0],memory_requests[1]);
        for (integer i=1;i<16;i++) if (!seen_masks[i]) $fatal(1,"uncovered quad mask %h",i);
        for (integer i=0;i<4;i++) if (!memory_requests[i]) $fatal(1,"uncovered resource %0d",i);
        $display("PASS Fury texture binding: seed=%0d requests=%0d descriptors=%0d switches_inflight=%0d max_pending=%0d stalls=%0d memory_reads=%0d/%0d/%0d/%0d ARGB+INDEX8 nearest+linear all_masks",
            seed,completed,desc_head,descriptor_while_pending,max_pending,request_stalls,memory_requests[0],memory_requests[1],memory_requests[2],memory_requests[3]);
        $finish;
    end
endmodule
