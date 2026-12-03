`timescale 1ns / 1ps
module tb_mygpu_axi_recovery_bridge;
    reg clk = 0;
    always #5 clk = ~clk;
    reg resetn = 0, isolate = 0;
    wire drained, fault;
    reg [4-1:0] s_axi_awid;
    reg [64-1:0] s_axi_awaddr;
    reg [8-1:0] s_axi_awlen;
    reg [3-1:0] s_axi_awsize;
    reg [2-1:0] s_axi_awburst;
    reg s_axi_awlock;
    reg [4-1:0] s_axi_awcache;
    reg [3-1:0] s_axi_awprot;
    reg [4-1:0] s_axi_awqos;
    reg s_axi_awvalid;
    wire s_axi_awready;
    reg [128-1:0] s_axi_wdata;
    reg [128/8-1:0] s_axi_wstrb;
    reg s_axi_wlast;
    reg s_axi_wvalid;
    wire s_axi_wready;
    wire [4-1:0] s_axi_bid;
    wire [2-1:0] s_axi_bresp;
    wire s_axi_bvalid;
    reg s_axi_bready;
    reg [4-1:0] s_axi_arid;
    reg [64-1:0] s_axi_araddr;
    reg [8-1:0] s_axi_arlen;
    reg [3-1:0] s_axi_arsize;
    reg [2-1:0] s_axi_arburst;
    reg s_axi_arlock;
    reg [4-1:0] s_axi_arcache;
    reg [3-1:0] s_axi_arprot;
    reg [4-1:0] s_axi_arqos;
    reg s_axi_arvalid;
    wire s_axi_arready;
    wire [4-1:0] s_axi_rid;
    wire [128-1:0] s_axi_rdata;
    wire [2-1:0] s_axi_rresp;
    wire s_axi_rlast;
    wire s_axi_rvalid;
    reg s_axi_rready;
    wire [4-1:0] m_axi_awid;
    wire [64-1:0] m_axi_awaddr;
    wire [8-1:0] m_axi_awlen;
    wire [3-1:0] m_axi_awsize;
    wire [2-1:0] m_axi_awburst;
    wire m_axi_awlock;
    wire [4-1:0] m_axi_awcache;
    wire [3-1:0] m_axi_awprot;
    wire [4-1:0] m_axi_awqos;
    wire m_axi_awvalid;
    reg m_axi_awready;
    wire [128-1:0] m_axi_wdata;
    wire [128/8-1:0] m_axi_wstrb;
    wire m_axi_wlast;
    wire m_axi_wvalid;
    reg m_axi_wready;
    reg [4-1:0] m_axi_bid;
    reg [2-1:0] m_axi_bresp;
    reg m_axi_bvalid;
    wire m_axi_bready;
    wire [4-1:0] m_axi_arid;
    wire [64-1:0] m_axi_araddr;
    wire [8-1:0] m_axi_arlen;
    wire [3-1:0] m_axi_arsize;
    wire [2-1:0] m_axi_arburst;
    wire m_axi_arlock;
    wire [4-1:0] m_axi_arcache;
    wire [3-1:0] m_axi_arprot;
    wire [4-1:0] m_axi_arqos;
    wire m_axi_arvalid;
    reg m_axi_arready;
    reg [4-1:0] m_axi_rid;
    reg [128-1:0] m_axi_rdata;
    reg [2-1:0] m_axi_rresp;
    reg m_axi_rlast;
    reg m_axi_rvalid;
    wire m_axi_rready;
    mygpu_axi_recovery_bridge dut (
        .clk(clk), .resetn(resetn), .isolate(isolate), .drained(drained), .fault(fault),
        .s_axi_awid(s_axi_awid),
        .s_axi_awaddr(s_axi_awaddr),
        .s_axi_awlen(s_axi_awlen),
        .s_axi_awsize(s_axi_awsize),
        .s_axi_awburst(s_axi_awburst),
        .s_axi_awlock(s_axi_awlock),
        .s_axi_awcache(s_axi_awcache),
        .s_axi_awprot(s_axi_awprot),
        .s_axi_awqos(s_axi_awqos),
        .s_axi_awvalid(s_axi_awvalid),
        .s_axi_awready(s_axi_awready),
        .s_axi_wdata(s_axi_wdata),
        .s_axi_wstrb(s_axi_wstrb),
        .s_axi_wlast(s_axi_wlast),
        .s_axi_wvalid(s_axi_wvalid),
        .s_axi_wready(s_axi_wready),
        .s_axi_bid(s_axi_bid),
        .s_axi_bresp(s_axi_bresp),
        .s_axi_bvalid(s_axi_bvalid),
        .s_axi_bready(s_axi_bready),
        .s_axi_arid(s_axi_arid),
        .s_axi_araddr(s_axi_araddr),
        .s_axi_arlen(s_axi_arlen),
        .s_axi_arsize(s_axi_arsize),
        .s_axi_arburst(s_axi_arburst),
        .s_axi_arlock(s_axi_arlock),
        .s_axi_arcache(s_axi_arcache),
        .s_axi_arprot(s_axi_arprot),
        .s_axi_arqos(s_axi_arqos),
        .s_axi_arvalid(s_axi_arvalid),
        .s_axi_arready(s_axi_arready),
        .s_axi_rid(s_axi_rid),
        .s_axi_rdata(s_axi_rdata),
        .s_axi_rresp(s_axi_rresp),
        .s_axi_rlast(s_axi_rlast),
        .s_axi_rvalid(s_axi_rvalid),
        .s_axi_rready(s_axi_rready),
        .m_axi_awid(m_axi_awid),
        .m_axi_awaddr(m_axi_awaddr),
        .m_axi_awlen(m_axi_awlen),
        .m_axi_awsize(m_axi_awsize),
        .m_axi_awburst(m_axi_awburst),
        .m_axi_awlock(m_axi_awlock),
        .m_axi_awcache(m_axi_awcache),
        .m_axi_awprot(m_axi_awprot),
        .m_axi_awqos(m_axi_awqos),
        .m_axi_awvalid(m_axi_awvalid),
        .m_axi_awready(m_axi_awready),
        .m_axi_wdata(m_axi_wdata),
        .m_axi_wstrb(m_axi_wstrb),
        .m_axi_wlast(m_axi_wlast),
        .m_axi_wvalid(m_axi_wvalid),
        .m_axi_wready(m_axi_wready),
        .m_axi_bid(m_axi_bid),
        .m_axi_bresp(m_axi_bresp),
        .m_axi_bvalid(m_axi_bvalid),
        .m_axi_bready(m_axi_bready),
        .m_axi_arid(m_axi_arid),
        .m_axi_araddr(m_axi_araddr),
        .m_axi_arlen(m_axi_arlen),
        .m_axi_arsize(m_axi_arsize),
        .m_axi_arburst(m_axi_arburst),
        .m_axi_arlock(m_axi_arlock),
        .m_axi_arcache(m_axi_arcache),
        .m_axi_arprot(m_axi_arprot),
        .m_axi_arqos(m_axi_arqos),
        .m_axi_arvalid(m_axi_arvalid),
        .m_axi_arready(m_axi_arready),
        .m_axi_rid(m_axi_rid),
        .m_axi_rdata(m_axi_rdata),
        .m_axi_rresp(m_axi_rresp),
        .m_axi_rlast(m_axi_rlast),
        .m_axi_rvalid(m_axi_rvalid),
        .m_axi_rready(m_axi_rready)
    );
    integer checks = 0, aw_s = 0, aw_m = 0, ar_s = 0, ar_m = 0;
    integer w_s = 0, w_m = 0, w_consumed = 0, w_padding = 0;
    integer b_m = 0, r_m = 0, cycle = 0;
    integer wi = 0, wt = 0, k, j, batch, n, before_count;
    integer burst_len [0:31];
    integer read_burst_len [0:31];
    reg [92:0] expected_aw [0:4095], expected_ar [0:4095];
    reg [144:0] expected_w [0:16383];
    integer memory_wlen [0:4095];
    reg [3:0] memory_wid [0:4095];
    integer completed_b [0:15];
    integer memory_rlen [0:15][0:4095];
    integer memory_rhead [0:15], memory_rtail [0:15];
    reg aw_stalled = 0, ar_stalled = 0, w_stalled = 0;
    reg [92:0] saved_aw, saved_ar;
    reg [144:0] saved_w;
    reg random_stalls = 0, negative_test = 0;
    reg [31:0] rng = 32'h2dd567af;
    integer first_w_cycle = -1, last_w_cycle = -1, consecutive_w = 0, best_w = 0;
    integer last_r_cycle = -1, consecutive_r = 0, best_r = 0;
    wire [92:0] saw = {s_axi_awid,s_axi_awaddr,s_axi_awlen,s_axi_awsize,
                       s_axi_awburst,s_axi_awlock,s_axi_awcache,s_axi_awprot,s_axi_awqos};
    wire [92:0] maw = {m_axi_awid,m_axi_awaddr,m_axi_awlen,m_axi_awsize,
                       m_axi_awburst,m_axi_awlock,m_axi_awcache,m_axi_awprot,m_axi_awqos};
    wire [92:0] sar = {s_axi_arid,s_axi_araddr,s_axi_arlen,s_axi_arsize,
                       s_axi_arburst,s_axi_arlock,s_axi_arcache,s_axi_arprot,s_axi_arqos};
    wire [92:0] mar = {m_axi_arid,m_axi_araddr,m_axi_arlen,m_axi_arsize,
                       m_axi_arburst,m_axi_arlock,m_axi_arcache,m_axi_arprot,m_axi_arqos};

    task require;
        input condition;
        input [511:0] message;
        begin
            checks = checks + 1;
            if (condition !== 1'b1) begin
                $display("FAIL cycle=%0d: %0s", cycle, message);
                $fatal(1);
            end
        end
    endtask
    task ticks;
        input integer count;
        integer t;
        begin for (t=0; t<count; t=t+1) begin @(posedge clk); #2; end end
    endtask
    task reset_all;
        integer t;
        begin
            @(negedge clk);
            resetn=0; isolate=0; random_stalls=0; negative_test=0;
            s_axi_awvalid=0; s_axi_arvalid=0; s_axi_wvalid=0;
            s_axi_awid=0; s_axi_awaddr=0; s_axi_awlen=0; s_axi_awsize=4;
            s_axi_awburst=1; s_axi_awlock=0; s_axi_awcache=3;
            s_axi_awprot=0; s_axi_awqos=0;
            s_axi_arid=0; s_axi_araddr=0; s_axi_arlen=0; s_axi_arsize=4;
            s_axi_arburst=1; s_axi_arlock=0; s_axi_arcache=3;
            s_axi_arprot=0; s_axi_arqos=0;
            s_axi_wdata=0; s_axi_wstrb=16'hffff; s_axi_wlast=0;
            s_axi_bready=1; s_axi_rready=1;
            m_axi_awready=1; m_axi_arready=1; m_axi_wready=1;
            m_axi_bid=0; m_axi_bresp=0; m_axi_bvalid=0;
            m_axi_rid=0; m_axi_rdata=0; m_axi_rresp=0; m_axi_rlast=0; m_axi_rvalid=0;
            ticks(3);
            @(negedge clk); resetn=1;
            ticks(2);
            require(!fault && !drained, "base reset clears fault, running is not drained");
        end
    endtask
    task send_aw;
        input [3:0] id;
        input [7:0] len;
        input [63:0] addr;
        begin
            @(negedge clk); s_axi_awvalid=1; s_axi_awid=id; s_axi_awlen=len; s_axi_awaddr=addr;
            s_axi_awsize=addr[2:0]; s_axi_awburst=addr[4:3]; s_axi_awlock=addr[5];
            s_axi_awcache=addr[9:6]; s_axi_awprot=addr[12:10]; s_axi_awqos=addr[16:13];
            @(posedge clk); while (!s_axi_awready) @(posedge clk);
            #1; s_axi_awvalid=0;
        end
    endtask
    task send_ar;
        input [3:0] id;
        input [7:0] len;
        input [63:0] addr;
        begin
            @(negedge clk); s_axi_arvalid=1; s_axi_arid=id; s_axi_arlen=len; s_axi_araddr=addr;
            s_axi_arsize=addr[2:0]; s_axi_arburst=addr[4:3]; s_axi_arlock=addr[5];
            s_axi_arcache=addr[9:6]; s_axi_arprot=addr[12:10]; s_axi_arqos=addr[16:13];
            @(posedge clk); while (!s_axi_arready) @(posedge clk);
            #1; s_axi_arvalid=0;
        end
    endtask
    task send_w;
        input [127:0] data;
        input [15:0] strb;
        input last;
        begin
            @(negedge clk); s_axi_wvalid=1; s_axi_wdata=data; s_axi_wstrb=strb; s_axi_wlast=last;
            @(posedge clk); while (!s_axi_wready) @(posedge clk);
            #1; s_axi_wvalid=0;
        end
    endtask
    task send_b;
        input [3:0] id;
        begin
            @(negedge clk); m_axi_bvalid=1; m_axi_bid=id; m_axi_bresp=id[1:0];
            @(posedge clk); while (!m_axi_bready) @(posedge clk);
            #1; m_axi_bvalid=0;
        end
    endtask
    task send_r;
        input [3:0] id;
        input last;
        begin
            @(negedge clk); m_axi_rvalid=1; m_axi_rid=id;
            m_axi_rdata={rng, rng^32'haaaabbbb, rng+32'd7, rng-32'd8};
            m_axi_rresp=id[1:0]; m_axi_rlast=last;
            @(posedge clk); while (!m_axi_rready) @(posedge clk);
            #1; m_axi_rvalid=0;
        end
    endtask
    // Hold the registered address until it can handshake on exactly the same
    // edge as R. This exercises public AXI behavior without inspecting queues.
    task send_ar_with_r;
        input [3:0] arid;
        input [7:0] len;
        input [63:0] addr;
        input [3:0] rid;
        input last;
        input integer hold_cycles;
        begin
            m_axi_arready=0;
            send_ar(arid,len,addr);
            @(negedge clk);
            m_axi_rvalid=1; m_axi_rid=rid; m_axi_rlast=last;
            m_axi_rdata={rng,rng^32'h81d923a7,rng+32'd9,rng-32'd4};
            m_axi_rresp=rid[1:0];
            s_axi_rready=(hold_cycles==0); m_axi_arready=(hold_cycles==0);
            if(hold_cycles>0)begin
                ticks(hold_cycles);
                require(!m_axi_rready&&m_axi_arvalid&&!fault,"AR/R remain pending during directed stall");
                @(negedge clk); s_axi_rready=1; m_axi_arready=1;
            end
            #1;
            require(m_axi_arvalid&&m_axi_arready&&m_axi_rvalid&&m_axi_rready,
                    "directed AR and R handshake on the same clock");
            @(posedge clk); #1; m_axi_rvalid=0;
            require(!fault,"simultaneous valid AR/R preserves burst accounting");
        end
    endtask
    task wait_idle;
        integer timeout;
        begin
            timeout=0;
            while ((wi != aw_m || aw_m != aw_s || ar_m != ar_s || m_axi_wvalid) && timeout<2000) begin
                ticks(1); timeout=timeout+1;
            end
            require(timeout<2000,"all write data and offered addresses accepted");
        end
    endtask
    task expect_drained;
        integer timeout;
        begin
            timeout=0;
            while (!drained && timeout<2000) begin ticks(1); timeout=timeout+1; end
            require(timeout<2000 && !fault,"isolated outstanding work drained");
            require(!s_axi_awready && !s_axi_arready && !s_axi_wready,"isolation rejects new work");
            require(wi==aw_m && aw_m==aw_s && ar_m==ar_s,"no accepted address or W beat lost");
        end
    endtask

    always @(negedge clk) begin
        rng <= {rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
        if (random_stalls) begin
            m_axi_awready <= rng[0] || rng[4];
            m_axi_arready <= rng[1] || rng[5];
            m_axi_wready <= rng[2] || rng[6];
            s_axi_rready <= rng[3] || rng[7];
            s_axi_bready <= rng[8] || rng[9];
        end
    end

    always @(posedge clk) begin
        cycle=cycle+1;
        if (!resetn) begin
            aw_s=0; aw_m=0; ar_s=0; ar_m=0; w_s=0; w_m=0; w_consumed=0;
            w_padding=0; b_m=0; r_m=0; wi=0; wt=0;
            aw_stalled=0; ar_stalled=0; w_stalled=0;
            first_w_cycle=-1; last_w_cycle=-1; consecutive_w=0; best_w=0;
            last_r_cycle=-1; consecutive_r=0; best_r=0;
            for(k=0;k<16;k=k+1) begin completed_b[k]=0; memory_rhead[k]=0; memory_rtail[k]=0; end
        end else begin
            if (aw_stalled) require(m_axi_awvalid && maw===saved_aw,"AW remains stable across stall/isolate");
            if (ar_stalled) require(m_axi_arvalid && mar===saved_ar,"AR remains stable across stall/isolate");
            if (w_stalled) require(m_axi_wvalid && {m_axi_wdata,m_axi_wstrb,m_axi_wlast}===saved_w,"W remains stable across stall/isolate");
            aw_stalled=m_axi_awvalid&&!m_axi_awready; saved_aw=maw;
            ar_stalled=m_axi_arvalid&&!m_axi_arready; saved_ar=mar;
            w_stalled=m_axi_wvalid&&!m_axi_wready; saved_w={m_axi_wdata,m_axi_wstrb,m_axi_wlast};
            if(s_axi_awvalid&&s_axi_awready) begin expected_aw[aw_s]=saw; aw_s=aw_s+1; end
            if(s_axi_arvalid&&s_axi_arready) begin expected_ar[ar_s]=sar; ar_s=ar_s+1; end
            if(s_axi_wvalid&&s_axi_wready) begin expected_w[w_s]={s_axi_wdata,s_axi_wstrb,s_axi_wlast}; w_s=w_s+1; end
            if(m_axi_awvalid&&m_axi_awready) begin
                require(aw_m<aw_s && maw===expected_aw[aw_m],"AW payload and order preserved");
                memory_wlen[aw_m]=m_axi_awlen; memory_wid[aw_m]=m_axi_awid; aw_m=aw_m+1;
            end
            if(m_axi_arvalid&&m_axi_arready) begin
                require(ar_m<ar_s && mar===expected_ar[ar_m],"AR payload and order preserved");
                memory_rlen[m_axi_arid][memory_rtail[m_axi_arid]]=m_axi_arlen;
                memory_rtail[m_axi_arid]=memory_rtail[m_axi_arid]+1; ar_m=ar_m+1;
            end
            if(m_axi_wvalid&&m_axi_wready) begin
                require(wi<aw_m,"W never reaches DDR without accepted AW");
                require(m_axi_wlast==(memory_wlen[wi]==0),"every downstream WLAST matches AWLEN");
                if(w_consumed<w_s) begin
                    require({m_axi_wdata,m_axi_wstrb}===expected_w[w_consumed][144:1],"accepted W payload/strobes preserved");
                    if(!negative_test) require(m_axi_wlast===expected_w[w_consumed][0],"normal WLAST preserved");
                    w_consumed=w_consumed+1;
                end else begin
                    require((isolate||fault)&&m_axi_wstrb==0,"abandoned beats use zero byte enables");
                    w_padding=w_padding+1;
                end
                if(memory_wlen[wi]==0) begin completed_b[memory_wid[wi]]=completed_b[memory_wid[wi]]+1; wi=wi+1; end
                else memory_wlen[wi]=memory_wlen[wi]-1;
                w_m=w_m+1;
                if(last_w_cycle==cycle-1) consecutive_w=consecutive_w+1; else consecutive_w=1;
                if(consecutive_w>best_w) best_w=consecutive_w;
                last_w_cycle=cycle;
                if(first_w_cycle<0)first_w_cycle=cycle;
            end
            if(m_axi_bvalid&&m_axi_bready) begin
                if(!negative_test)require(completed_b[m_axi_bid]>0,"B corresponds to completed write of matching ID");
                if(completed_b[m_axi_bid]>0)completed_b[m_axi_bid]=completed_b[m_axi_bid]-1;
                if(!isolate&&!fault)require(s_axi_bvalid&&s_axi_bid==m_axi_bid&&s_axi_bresp==m_axi_bresp,"B forwarded unchanged");
                b_m=b_m+1;
            end
            if(m_axi_rvalid&&m_axi_rready) begin
                if(!negative_test)begin
                    require(memory_rhead[m_axi_rid]<memory_rtail[m_axi_rid],"R has matching AR ID");
                    require(m_axi_rlast==(memory_rlen[m_axi_rid][memory_rhead[m_axi_rid]]==0),"R model length matches");
                end
                if(memory_rhead[m_axi_rid]<memory_rtail[m_axi_rid])begin
                    if(memory_rlen[m_axi_rid][memory_rhead[m_axi_rid]]==0)memory_rhead[m_axi_rid]=memory_rhead[m_axi_rid]+1;
                    else memory_rlen[m_axi_rid][memory_rhead[m_axi_rid]]=memory_rlen[m_axi_rid][memory_rhead[m_axi_rid]]-1;
                end
                if(!isolate&&!fault)require(s_axi_rvalid&&s_axi_rid==m_axi_rid&&s_axi_rdata==m_axi_rdata&&s_axi_rresp==m_axi_rresp&&s_axi_rlast==m_axi_rlast,"R forwarded unchanged");
                r_m=r_m+1;
                if(last_r_cycle==cycle-1) consecutive_r=consecutive_r+1; else consecutive_r=1;
                if(consecutive_r>best_r) best_r=consecutive_r;
                last_r_cycle=cycle;
            end
            if(isolate||fault)require(!s_axi_awready&&!s_axi_arready&&!s_axi_wready&&!s_axi_rvalid&&!s_axi_bvalid,"blocked core gets no transfers");
            if(drained)begin
                require(aw_m==b_m && wi==aw_m,"drained waits for all writes and B responses");
                for(k=0;k<16;k=k+1) require(memory_rhead[k]==memory_rtail[k],"drained waits for each read ID and full length");
            end
        end
    end

    initial begin
        reset_all();
        // W-before-AW must backpressure without ever presenting orphan data.
        @(negedge clk); s_axi_wvalid=1; s_axi_wdata=128'h1234; s_axi_wlast=1;
        ticks(6); require(!s_axi_wready&&!m_axi_wvalid,"W-before-AW waits for address credit");
        send_aw(3,0,64'hffeeddccaabb0010);
        @(posedge clk); while(!s_axi_wready)@(posedge clk);
        #1; s_axi_wvalid=0;
        wait_idle(); send_b(3);
        @(negedge clk); isolate=1; expect_drained();
        @(negedge clk); isolate=0;
        send_ar(2,0,64'h0123456789010010); ticks(3); send_r(2,1);
        @(negedge clk); isolate=1; expect_drained();
        $display("PASS recovery: W-before-AW and resume after drain");

        reset_all();
        m_axi_awready=0; send_aw(5,3,64'hfabcabcd120010);
        ticks(3); @(negedge clk); isolate=1; s_axi_awaddr=64'hbad;
        ticks(12); require(!drained&&m_axi_awvalid,"stalled AW survives isolation");
        @(negedge clk); m_axi_awready=1;
        wait_idle(); require(w_padding==4,"stalled AW drains all W with zero strobes");
        ticks(30); require(!drained,"late B prevents drained"); send_b(5); expect_drained();
        $display("PASS recovery: stalled AW and late B");

        reset_all();
        send_aw(9,7,64'h0010203040500010); ticks(2);
        @(negedge clk); m_axi_wready=0;
        send_w(128'hfedcba98765432100123456789abcdef,16'h52af,0);
        ticks(3); @(negedge clk); isolate=1;
        ticks(10); require(!drained,"stalled W survives isolation");
        @(negedge clk); m_axi_wready=1;
        wait_idle(); require(w_consumed==1&&w_padding==7,"held W preserved, only remaining W padded");
        send_b(9); expect_drained();
        $display("PASS recovery: stalled W preserved with zero-strobe tail");

        reset_all();
        send_aw(7,7,64'h12340010);
        send_w(11,16'hffff,0); send_w(12,16'hfff0,0); send_w(13,16'h000f,0);
        @(negedge clk); isolate=1; s_axi_rready=0; s_axi_bready=0;
        wait_idle(); require(w_consumed==3&&w_padding==5,"midburst isolation preserves accepted prefix");
        send_b(7); expect_drained();
        $display("PASS recovery: midburst abort and abandoned core backpressure");

        reset_all(); m_axi_arready=0;
        send_ar(6,3,64'h98760010); ticks(3);
        @(negedge clk); isolate=1; s_axi_araddr=64'hbad;
        ticks(10); require(!drained&&m_axi_arvalid,"offered AR cannot be withdrawn");
        @(negedge clk); m_axi_arready=1; s_axi_rready=0;
        ticks(3); send_r(6,0); ticks(11); require(!drained,"partial R cannot drain read");
        send_r(6,0); send_r(6,0); ticks(50); require(!drained,"missing final R blocks success indefinitely");
        send_r(6,1); expect_drained();
        $display("PASS recovery: stalled AR, late R, missing DDR response");

        // Fill both 32-transaction windows, using each ID twice. No responses
        // are permitted to grant capacity before real W/R completion.
        reset_all();
        for(n=0;n<32;n=n+1)send_aw(n%16,1,64'h10000000+n*16);
        for(n=0;n<32;n=n+1)send_ar(n%16,2,64'h20000000+n*16);
        ticks(3);
        @(negedge clk); s_axi_awvalid=1; s_axi_arvalid=1;
        ticks(5); require(!s_axi_awready&&!s_axi_arready&&aw_s==32&&ar_s==32,"32 outstanding limit includes pending addresses");
        @(negedge clk); isolate=1; s_axi_awvalid=0; s_axi_arvalid=0; s_axi_bready=0; s_axi_rready=0;
        wait_idle(); require(w_padding==64,"all outstanding write bursts padded");
        for(n=31;n>=0;n=n-1)send_b(n%16);
        // Interleave read beats among IDs; repeated bursts stay ordered per ID.
        for(batch=0;batch<2;batch=batch+1)
            for(j=0;j<3;j=j+1)
                for(n=15;n>=0;n=n-1)send_r(n,j==2);
        expect_drained();
        $display("PASS recovery: 32 outstanding writes/reads, repeated IDs and interleaved responses");

        // Sustained registered forwarding must accept/emit one W per clock.
        reset_all();
        send_aw(1,63,64'h20000010);
        for(n=0;n<64;n=n+1)send_w(n,16'hffff,n==63);
        wait_idle(); require(best_w==64,"W throughput remains one beat per cycle");
        send_b(1); @(negedge clk); isolate=1; expect_drained();
        $display("PASS recovery: sustained one-beat-per-cycle W throughput");

        reset_all(); random_stalls=1;
        for(batch=0;batch<12;batch=batch+1)begin
            for(n=0;n<16;n=n+1)begin
                burst_len[n]=(rng>>3)&7; read_burst_len[n]=(rng>>12)&7;
                send_aw(n,burst_len[n],{rng,rng});
                send_ar(n,read_burst_len[n],{rng,rng});
            end
            for(n=0;n<16;n=n+1)
                for(j=0;j<=burst_len[n];j=j+1)send_w({rng,rng^32'hdeadbeef,rng+32'd7,rng-32'd3},rng,j==burst_len[n]);
            wait_idle();
            for(n=15;n>=0;n=n-1)begin
                send_b(n);
                for(j=0;j<=read_burst_len[n];j=j+1)send_r(n,j==read_burst_len[n]);
            end
        end
        @(negedge clk); isolate=1; expect_drained();
        require(aw_m==192&&ar_m==192&&b_m==192,"randomized run completes every transaction");
        $display("PASS recovery: randomized stalls and sidebands, writes=%0d W=%0d reads=%0d R=%0d",aw_m,w_m,ar_m,r_m);

        // Exercise ring wrap with every outstanding request using one ID.
        reset_all();
        for(batch=0;batch<2;batch=batch+1)begin
            for(n=0;n<32;n=n+1)send_aw(3,0,64'h10000000+n*16);
            for(n=0;n<32;n=n+1)send_ar(11,n%4,64'h20000000+n*16);
            for(n=0;n<32;n=n+1)send_w(n,16'hffff,1);
            wait_idle();
            for(n=0;n<32;n=n+1)send_b(3);
            for(n=0;n<32;n=n+1)
                for(j=0;j<=n%4;j=j+1)send_r(11,j==n%4);
        end
        @(negedge clk); isolate=1; expect_drained();
        $display("PASS recovery: 32 same-ID transactions and FIFO pointer wrap");

        // With one outstanding burst, same-ID AR plus its final R replaces the
        // current length directly. Different lengths expose stale-head reuse.
        reset_all();
        send_ar(12,0,64'h30000000); ticks(2);
        send_ar_with_r(12,3,64'h30000010,12,1,0);
        send_r(12,0); send_r(12,0); send_r(12,0);
        send_ar_with_r(12,0,64'h30000020,12,1,3);
        send_r(12,1);
        @(negedge clk); isolate=1; expect_drained();
        require(ar_m==3&&r_m==6,"single outstanding same-ID replacement retains every burst");
        $display("PASS recovery: same-ID final R and AR with a single outstanding burst");

        // With queued work, the older queued length must win over an AR
        // accepted on the final-R edge, even when that AR has the same ID.
        reset_all();
        send_ar(4,0,64'h31000000); send_ar(4,2,64'h31000010); ticks(2);
        send_ar_with_r(4,1,64'h31000020,4,1,2);
        send_r(4,0); send_r(4,0); send_r(4,1);
        send_r(4,0); send_r(4,1);
        @(negedge clk); isolate=1; expect_drained();
        require(ar_m==3&&r_m==6,"queued same-ID burst precedes simultaneous new AR");
        $display("PASS recovery: queued same-ID promotion precedes newly accepted AR");

        reset_all();
        send_ar(7,2,64'h32000000); ticks(2);
        send_ar_with_r(7,0,64'h32000010,7,0,0);
        send_r(7,0); send_r(7,1); send_r(7,1);
        @(negedge clk); isolate=1; expect_drained();
        require(ar_m==2&&r_m==4,"nonfinal R decrements current burst without changing queued AR");
        $display("PASS recovery: nonfinal R concurrent with same-ID AR");

        // Independent IDs may enqueue and retire on the same clock. Interleave
        // their remaining responses so neither length can alias the other.
        reset_all();
        send_ar(2,0,64'h33000000); send_ar(2,1,64'h33000010); ticks(2);
        send_ar_with_r(13,2,64'h33000020,2,1,2);
        send_r(13,0); send_r(2,0); send_r(13,0); send_r(2,1); send_r(13,1);
        @(negedge clk); isolate=1; expect_drained();
        require(ar_m==3&&r_m==6,"cross-ID simultaneous push/pop preserves both queues");
        $display("PASS recovery: cross-ID AR enqueue and final R with interleaved responses");

        // Lengths change at every boundary; registered length promotion must
        // not insert a bubble or mistake the next burst's first beat for last.
        reset_all();
        for(n=0;n<32;n=n+1)send_ar(9,n%4,64'h34000000+n*16);
        ticks(2);
        for(n=0;n<32;n=n+1)
            for(j=0;j<=n%4;j=j+1)send_r(9,j==n%4);
        require(best_r==80&&r_m==80,"R sustains one beat per clock across 32 unequal bursts");
        @(negedge clk); isolate=1; expect_drained();
        $display("PASS recovery: continuous R throughput across queued burst boundaries");

        // Maintain eight requests of one ID while pushing/retiring more than
        // three full queue depths. Unlike fill/drain batches, this wraps while
        // live entries remain and repeatedly promotes a length during enqueue.
        reset_all();
        for(n=0;n<8;n=n+1)send_ar(11,n%4,64'h35000000+n*16);
        ticks(2);
        for(n=0;n<96;n=n+1)begin
            for(j=0;j<n%4;j=j+1)send_r(11,0);
            send_ar_with_r(11,(n+8)%4,64'h35000000+(n+8)*16,11,1,(n%9==0)?2:0);
        end
        // Isolate while both a new AR and the current final R are stalled.
        // Isolation must consume the held R and later the offered AR, without
        // requiring the stopped core to release its response backpressure.
        m_axi_arready=0; send_ar(11,0,64'h35000680);
        @(negedge clk); s_axi_rready=0; m_axi_rvalid=1; m_axi_rid=11; m_axi_rlast=1;
        ticks(4); require(!m_axi_rready&&m_axi_arvalid&&!fault,"wrap scenario stalls before isolation");
        @(negedge clk); isolate=1;
        #1; require(m_axi_rready&&!s_axi_rvalid,"isolation drains held R despite stopped core");
        @(posedge clk); #1; m_axi_rvalid=0;
        ticks(3); require(!drained&&m_axi_arvalid,"wrapped queued reads and held AR prevent early drain");
        @(negedge clk); m_axi_arready=1;
        ticks(2);
        for(n=97;n<=104;n=n+1)
            for(j=0;j<=n%4;j=j+1)send_r(11,j==n%4);
        expect_drained();
        require(ar_m==105&&r_m==261,"never-empty wrapped read queue drains every beat");
        $display("PASS recovery: nonempty same-ID queue wrap, simultaneous enqueue, stalls and isolation");

        reset_all();
        // Both upstream channels may be asserted simultaneously, without a
        // downstream W appearing before the corresponding AW handshake.
        fork
            send_aw(8,255,64'h1000);
            send_w(0,16'hffff,0);
        join
        for(n=1;n<256;n=n+1)send_w(n,16'hffff,n==255);
        send_ar(15,255,64'h2000); wait_idle(); send_b(8);
        for(n=0;n<256;n=n+1)send_r(15,n==255);
        @(negedge clk); isolate=1; expect_drained();
        require(w_m==256 && r_m==256,"maximum AXI burst counts include all 256 beats");
        $display("PASS recovery: simultaneous AW/W and maximum 256-beat bursts");

        reset_all();
        // A zero-latency slave may supply its first R on the AR handshake.
        m_axi_arready=0; send_ar(10,1,64'h1000);
        @(negedge clk); m_axi_arready=1; m_axi_rvalid=1; m_axi_rid=10; m_axi_rlast=0;
        @(posedge clk); #1; m_axi_rvalid=0;
        send_r(10,1);
        m_axi_arready=0; send_ar(10,0,64'h2000);
        @(negedge clk); m_axi_arready=1; m_axi_rvalid=1; m_axi_rid=10; m_axi_rlast=1;
        @(posedge clk); #1; m_axi_rvalid=0;
        // The same applies to B and final-W acceptance.
        send_aw(10,0,64'h3000); ticks(2); m_axi_wready=0;
        send_w(128'h123456789,16'hffff,1);
        @(negedge clk); m_axi_wready=1; m_axi_bvalid=1; m_axi_bid=10;
        @(posedge clk); #1; m_axi_bvalid=0;
        @(negedge clk); isolate=1; expect_drained();
        $display("PASS recovery: same-cycle AR/R and final-W/B credits");

        // Protocol failures permanently fail closed, even if counters later empty.
        reset_all(); negative_test=1;
        send_aw(4,2,64'h1000); send_w(5,16'hffff,1);
        ticks(2); require(fault,"early WLAST faults");
        @(negedge clk); isolate=1; wait_idle(); send_b(4); ticks(3); require(!drained&&fault,"malformed W never gives recovery success");
        @(negedge clk); isolate=0; ticks(3); require(fault&&!s_axi_awready,"fault remains latched until base reset");

        reset_all(); negative_test=1;
        send_aw(4,0,64'h1000); send_w(5,16'hffff,0);
        ticks(2); require(fault,"missing WLAST faults");

        reset_all(); negative_test=1;
        send_ar(4,2,64'h1000); ticks(3); send_r(4,1);
        ticks(2); require(fault,"early RLAST faults");
        @(negedge clk); isolate=1; ticks(5); require(!drained,"phantom RLAST cannot retire outstanding read successfully");

        reset_all(); negative_test=1;
        send_ar(4,0,64'h1000); ticks(3); send_r(4,0);
        ticks(2); require(fault,"missing RLAST faults");

        reset_all(); negative_test=1;
        send_ar(4,0,64'h1000); ticks(3); send_r(7,1);
        ticks(2); require(fault,"unexpected RID faults");

        reset_all(); negative_test=1;
        send_aw(4,1,64'h1000); ticks(3); send_b(4);
        ticks(2); require(fault,"B before final W faults");

        reset_all(); negative_test=1;
        send_b(13); ticks(2); require(fault,"unexpected BID faults");
        @(negedge clk); isolate=1; ticks(4); require(!drained,"unsolicited response blocks drained");
        $display("PASS recovery: malformed WLAST/RLAST, wrong ID and premature/unexpected B fail closed");

        // Base reset intentionally flushes everything, unlike GPU soft reset.
        reset_all(); send_aw(2,9,64'h1234); send_ar(5,9,64'h5678); ticks(3);
        reset_all(); @(negedge clk); isolate=1; expect_drained();
        $display("PASS AXI recovery bridge: checks=%0d; stability, accounting, isolation, reset and resume",checks);
        $finish;
    end
    initial begin #5000000; $display("FAIL watchdog"); $fatal(1); end
endmodule
