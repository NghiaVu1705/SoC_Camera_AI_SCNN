`timescale 1ns/1ps
// Testbench for the EXTS bus path: AHB master BFM (like the AE350 EXTS port) -> eits_exts_ahb_slave
// -> eits_apb_cdc -> eits_engine_top (async neural clock) and eits_sys_csr (AHB clock).
// Checks: slot decode, illegal accesses return a 2-cycle AHB ERROR, the bus never hangs
// (neural clock stopped, neural domain in reset), pipelined back-to-back transfers, engine jobs
// through the bus, SYS registers.
// Run: sim/run_sim.sh OUT exts
module tb_exts_path;
    parameter NEURAL_HALF_NS = 5;      // 100 MHz neural clock (override with -P for 50/25 MHz)

    // ------------------------------------------------------------------ clocks / resets
    reg hclk = 1'b0;
    always #10 hclk = ~hclk;                           // 50 MHz AHB/APB
    reg nclk_en = 1'b1;
    reg nclk_raw = 1'b0;
    initial begin #3; forever #(NEURAL_HALF_NS) nclk_raw = ~nclk_raw; end
    wire nclk = nclk_raw & nclk_en;

    reg hresetn = 1'b0;
    reg nrst_n  = 1'b0;
    reg [1:0] alive_s = 2'b00;
    always @(posedge hclk) alive_s <= {alive_s[0], nrst_n};
    wire eng_alive = alive_s[1];

    // ------------------------------------------------------------------ AHB master signals
    reg         hsel = 1'b0;
    reg  [31:0] haddr = 32'd0;
    reg  [1:0]  htrans = 2'b00;
    reg         hwrite = 1'b0;
    reg  [2:0]  hsize = 3'b010;
    reg  [2:0]  hburst = 3'b000;
    reg  [3:0]  hprot = 4'd0;
    reg  [31:0] hwdata = 32'd0;
    wire [31:0] hrdata;
    wire        hready, hresp;

    // ------------------------------------------------------------------ DUT wiring (as in eits_soc_top)
    wire        eng_req, eng_write, eng_busy, eng_done, eng_err;
    wire [11:0] eng_addr;
    wire [31:0] eng_wdata, eng_rdata;
    wire        sys_wr, sys_err;
    wire [7:0]  sys_addr;
    wire [31:0] sys_wdata, sys_rdata;
    wire        psel, penable, pwrite, pready, pslverr;
    wire [11:0] paddr;
    wire [31:0] pwdata, prdata;
    wire        irq, busy_o, done_o, fault_o;
    wire [4:0]  led_value;
    wire        led_override;

    eits_exts_ahb_slave #(.HAS_CAM(1'b0), .TIMEOUT(1024)) u_exts (
        .hclk(hclk), .hresetn(hresetn),
        .hsel(hsel), .haddr(haddr), .htrans(htrans), .hwrite(hwrite), .hsize(hsize),
        .hburst(hburst), .hprot(hprot), .hwdata(hwdata),
        .hrdata(hrdata), .hready(hready), .hresp(hresp),
        .eng_alive(eng_alive), .eng_req(eng_req), .eng_write(eng_write), .eng_addr(eng_addr),
        .eng_wdata(eng_wdata), .eng_busy(eng_busy), .eng_done(eng_done),
        .eng_rdata(eng_rdata), .eng_err(eng_err),
        .sys_wr(sys_wr), .sys_addr(sys_addr), .sys_wdata(sys_wdata),
        .sys_rdata(sys_rdata), .sys_err(sys_err),
        .cam_wr(), .cam_rd(), .cam_addr(), .cam_wdata(),
        .cam_rdata(32'd0), .cam_ready(1'b1), .cam_err(1'b1),
        .vid_wr(), .vid_rd(), .vid_addr(), .vid_wdata(), .vid_rdata(32'd0), .vid_ready(1'b1), .vid_err(1'b0)
    );
    eits_apb_cdc u_cdc (
        .s_clk(hclk), .s_rst_n(hresetn),
        .s_req(eng_req), .s_write(eng_write), .s_addr(eng_addr), .s_wdata(eng_wdata),
        .s_busy(eng_busy), .s_done(eng_done), .s_rdata(eng_rdata), .s_err(eng_err),
        .d_clk(nclk), .d_rst_n(nrst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr)
    );
    eits_engine_top #(.CLK_MHZ(16'd100)) u_eng (
        .clk_neural(nclk), .rst_n(nrst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .irq(irq), .busy_o(busy_o), .done_o(done_o), .fault_o(fault_o)
    );
    eits_sys_csr #(.BUILD_ID(32'd20261107), .NEURAL_MHZ(16'd100), .AHB_MHZ(16'd50), .FEATURES(4'b0001)) u_sys (
        .hclk(hclk), .hresetn(hresetn),
        .sys_wr(sys_wr), .sys_addr(sys_addr), .sys_wdata(sys_wdata),
        .sys_rdata(sys_rdata), .sys_err(sys_err),
        .status_in(4'b0011), .led_value(led_value), .led_override(led_override)
    );

    // ------------------------------------------------------------------ AHB BFM
    integer errors = 0;
    integer checks = 0;
    reg [31:0] q;
    reg        qerr;

    task check(input [255:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("MISMATCH %0s got=%08x exp=%08x t=%0t", name, got, exp, $time);
            end
        end
    endtask

    // one non-pipelined transfer; sets q / qerr
    task ahb_xfer(input w, input [31:0] a, input [31:0] d, input [2:0] size);
        begin
            @(posedge hclk); #1;
            hsel = 1'b1; htrans = 2'b10; haddr = a; hwrite = w; hsize = size; hburst = 3'b000;
            @(posedge hclk);
            while (hready !== 1'b1) @(posedge hclk);       // address phase accepted at this edge
            #1;
            hsel = 1'b0; htrans = 2'b00; hwdata = d;       // data phase starts
            @(posedge hclk);
            while (hready !== 1'b1) @(posedge hclk);       // data phase completes (wait states / error cycle 1)
            q = hrdata; qerr = hresp;
            #1;
        end
    endtask
    task wr32(input [31:0] a, input [31:0] d); begin ahb_xfer(1'b1, a, d, 3'b010); end endtask
    task rd32(input [31:0] a); begin ahb_xfer(1'b0, a, 32'd0, 3'b010); end endtask

    // two pipelined reads: second address presented in the data phase of the first
    reg [31:0] q1, q2;
    reg        e1, e2;
    task rd_pipelined(input [31:0] a1, input [31:0] a2);
        begin
            @(posedge hclk); #1;
            hsel = 1'b1; htrans = 2'b10; haddr = a1; hwrite = 1'b0; hsize = 3'b010;
            @(posedge hclk);
            while (hready !== 1'b1) @(posedge hclk);
            #1;
            haddr = a2; htrans = 2'b10;                    // address phase of #2 overlaps data phase of #1
            @(posedge hclk);
            while (hready !== 1'b1) @(posedge hclk);       // data phase of #1 done AND address #2 accepted
            q1 = hrdata; e1 = hresp;
            #1;
            hsel = 1'b0; htrans = 2'b00;
            @(posedge hclk);
            while (hready !== 1'b1) @(posedge hclk);
            q2 = hrdata; e2 = hresp;
            #1;
        end
    endtask

    // ------------------------------------------------------------------ job loading through the bus
    parameter JW = 613;
    reg [31:0] mem [0:16*JW-1];
    reg [1023:0] vecfile;
    integer i, base, ok, n;
    task load_job_bus(input integer j);
        begin
            base = j * JW;
            wr32(32'hE8000040, mem[base]);
            for (i = 0; i < 12; i = i + 1) wr32(32'hE8000100 + 4*i, mem[base + 1 + i]);
            for (i = 0; i < 12; i = i + 1) wr32(32'hE8000140 + 4*i, mem[base + 13 + i]);
            for (i = 0; i < 12; i = i + 1) wr32(32'hE8000180 + 4*i, mem[base + 25 + i]);
            for (i = 0; i < 128; i = i + 1) wr32(32'hE8000200 + 4*i, mem[base + 37 + i]);
            for (i = 0; i < 192; i = i + 1) wr32(32'hE8000400 + (i/48)*32'hC0 + (i%48)*4, mem[base + 165 + i]);
        end
    endtask

    integer pp, w, npix;
    reg [31:0] stcfg;
    initial begin
        if (!$value$plusargs("VEC=%s", vecfile)) vecfile = "vectors.hex";
        $readmemh(vecfile, mem);
        repeat (10) @(posedge hclk);
        #2 hresetn = 1'b1;

        // ---- neural domain still in reset: ENGINE access must ERROR, SYS must work
        rd32(32'hE8000000); check("ENG_in_reset_err", {31'd0, qerr}, 32'd1);
        rd32(32'hE8010000); check("SYS_ID_during_eng_reset", q, 32'h5359_5331);
        check("SYS_ID_err", {31'd0, qerr}, 32'd0);

        #50 nrst_n = 1'b1;
        repeat (10) @(posedge hclk);

        // ---- identity through the bus
        rd32(32'hE8000000); check("ENG_ID", q, 32'h4549_5453); check("ENG_ID_err", {31'd0, qerr}, 32'd0);
        rd32(32'hE8000024); check("ENG_VERSION", q, 32'd1);
        rd32(32'hE8010004); check("SYS_BUILD", q, 32'd20261107);
        rd32(32'hE8010008); check("SYS_CLKINFO", q, {16'd50, 16'd100});
        rd32(32'hE801000C); check("SYS_STATUS", q, 32'h3);
        rd32(32'hE8010020); check("SYS_FEATURES", q, 32'h1);

        // ---- SYS scratch / LED
        wr32(32'hE8010010, 32'hA5A5_5A5A);
        rd32(32'hE8010010); check("SCRATCH0", q, 32'hA5A5_5A5A);
        wr32(32'hE8010014, 32'hFFFF_FFFF);
        rd32(32'hE8010014); check("SCRATCH1", q, 32'hFFFF_FFFF);
        wr32(32'hE8010018, 32'h0000_011F);
        rd32(32'hE8010018); check("LED", q, 32'h0000_011F);
        check("LED_pins", {26'd0, led_override, led_value}, 32'h3F);
        wr32(32'hE8010018, 32'h0);
        rd32(32'hE801001C); begin : up1 reg [31:0] u1; u1 = q; rd32(32'hE801001C); checks = checks + 1;
            if (!(q > u1)) begin errors = errors + 1; $display("UPTIME not increasing"); end end

        // ---- illegal accesses -> AHB ERROR (2 cycles), bus keeps working afterwards
        wr32(32'hE8010000, 32'd1);            check("WR_SYS_ID_err", {31'd0, qerr}, 32'd1);
        rd32(32'hE8010030);                   check("RD_SYS_unmapped_err", {31'd0, qerr}, 32'd1);
        rd32(32'hE8000050);                   check("RD_ENG_unmapped_err", {31'd0, qerr}, 32'd1);
        rd32(32'hE8001000);                   check("RD_ENG_beyond_4K_err", {31'd0, qerr}, 32'd1);
        rd32(32'hE8020000);                   check("RD_CAM_slot_err(no cam)", {31'd0, qerr}, 32'd1);
        rd32(32'hE9000000);                   check("RD_outside_slots_err", {31'd0, qerr}, 32'd1);
        ahb_xfer(1'b0, 32'hE8000000, 32'd0, 3'b000); check("RD_byte_err", {31'd0, qerr}, 32'd1);
        ahb_xfer(1'b0, 32'hE8000000, 32'd0, 3'b001); check("RD_half_err", {31'd0, qerr}, 32'd1);
        ahb_xfer(1'b0, 32'hE8000001, 32'd0, 3'b010); check("RD_unaligned_err", {31'd0, qerr}, 32'd1);
        rd32(32'hE8000000);                   check("ENG_ID_after_errors", q, 32'h4549_5453);
        check("ENG_ID_after_errors_err", {31'd0, qerr}, 32'd0);

        // ---- pipelined back-to-back reads
        rd_pipelined(32'hE8010000, 32'hE8000000);
        check("PIPE_q1", q1, 32'h5359_5331); check("PIPE_q2", q2, 32'h4549_5453);
        check("PIPE_e", {30'd0, e1, e2}, 32'd0);
        rd_pipelined(32'hE8010000, 32'hE8010004);
        check("PIPE_sys_q1", q1, 32'h5359_5331); check("PIPE_sys_q2", q2, 32'd20261107);
        rd_pipelined(32'hE8010030, 32'hE8010000);   // first errors, second must be cancelled by the master
        check("PIPE_err_e1", {31'd0, e1}, 32'd1);

        // ---- an engine job through the bus (jobs 1 and 2 of the vector file)
        wr32(32'hE8000004, 32'h5);            // ENABLE | IRQ_EN
        for (n = 1; n <= 2; n = n + 1) begin
            load_job_bus(n);
            wr32(32'hE8000014, 32'h0000_9000 + n);
            ok = 0;
            for (i = 0; i < 400 && !ok; i = i + 1) begin
                rd32(32'hE8000008);
                if (q[7]) ok = 1;
            end
            check("BUS_JOB_DONE", ok, 32'd1);
            stcfg = mem[n*JW];
            npix = stcfg[3:0] + 1;
            for (pp = 0; pp < npix; pp = pp + 1)
                for (w = 0; w < 32; w = w + 1) begin
                    rd32(32'hE8000800 + pp*32'h80 + w*4);
                    check("BUS_RESULT", q, mem[n*JW + 357 + pp*32 + w]);
                    check("BUS_RESULT_err", {31'd0, qerr}, 32'd0);
                end
            wr32(32'hE800000C, 32'h1);
        end

        // ---- neural clock stopped: bounded ERROR, no hang; after restart the bus recovers
        nclk_en = 1'b0;
        #100;
        rd32(32'hE8000000);                   check("STOPPED_CLK_err", {31'd0, qerr}, 32'd1);
        rd32(32'hE8010000);                   check("SYS_ok_while_nclk_stopped", q, 32'h5359_5331);
        nclk_en = 1'b1;
        repeat (200) @(posedge hclk);
        rd32(32'hE8000000);                   check("RECOVER_ID", q, 32'h4549_5453);
        check("RECOVER_err", {31'd0, qerr}, 32'd0);

        // ---- engine reset while alive_s still high for 2 cycles is tolerated; then error
        nrst_n = 1'b0;
        repeat (6) @(posedge hclk);
        rd32(32'hE8000000);                   check("ENG_reset_again_err", {31'd0, qerr}, 32'd1);
        nrst_n = 1'b1;
        repeat (10) @(posedge hclk);
        rd32(32'hE8000000);                   check("ENG_back_after_reset", q, 32'h4549_5453);

        $display("TB_EXTS: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end

    initial begin
        #400_000_000;
        $display("TB_EXTS: FAIL watchdog (checks=%0d errors=%0d)", checks, errors);
        $finish;
    end
endmodule
