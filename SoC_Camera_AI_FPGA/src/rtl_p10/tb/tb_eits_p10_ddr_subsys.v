`timescale 1ns/1ps
// tb_eits_p10_ddr_subsys - self-checking TB of eits_p10_ddr_subsys (P8-03b/c/d/e).
//
// Replaces the previous TB, whose DDR model ignored the byte mask, read a command bit that Spec D.6
// defines the other way round and executed 8-beat bursts under one command.  The DDR here is
// Verification/soc_sim/models/ddr3_native_model.v, instantiated unmodified.
//
// Dropped old checks (they encode the old, wrong contract): single-command 8-beat VFB read/write
// bursts, "vfb_cmd[0]=1 means write", `credit == 8` for clients 2/3 (the credit counter no longer
// exists), mi_burst = 8-beat mode.  Kept (rewritten against an independent reference): VFB / DMA /
// CPU data integrity, DMA done / irq / error behaviour, descriptor chaining, AHB size / alignment
// ERROR, concurrent traffic.
//
// Independent references: pat()-based image + per-region reference arrays updated by this TB;
// native protocol monitor (cmd in {0,1}, addr[2:0] = 0, wr_data_end = wr_data_en, hold until
// accepted); end-of-test memory compare of the touched regions.
//
// Regions (beat index): VFB read 0x00000.., DMA read 0x04000.., CPU read 0x0C000.., VFB write
// 0x10000.., DMA write 0x11000.., CPU write 0x12000.. (4096 beats each for writes).
module tb_eits_p10_ddr_subsys;
    reg clk = 1'b0;                          // dma_clk, 100 MHz
    always #5 clk = ~clk;
    reg hclk = 1'b0;                         // ddr_hclk, 50 MHz, unrelated phase
    initial begin #3.7; forever #10 hclk = ~hclk; end
    reg rst_n = 1'b0, hresetn = 1'b0;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    integer checks = 0, errors = 0;
    task automatic check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; if (errors < 40) $display("FAIL: %0s at cyc=%0d", msg, cyc); end
        end
    endtask
    reg [31:0] rng = 32'h5DEECE66;
    integer seed_x = 0;                              // soak runs: +SEEDX=<n> xors n into every fixed seed (0 = regression seeds)
    task automatic rnd(output [31:0] v);
        reg [31:0] x;
        begin x = rng; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); rng = x; v = x; end
    endtask
    function automatic [31:0] h32(input [31:0] x);
        reg [31:0] v;
        begin v = x * 32'h9E3779B1; v = v ^ (v >> 15); v = v * 32'h85EBCA6B; v = v ^ (v >> 13); h32 = v; end
    endfunction
    function automatic [255:0] pat(input [31:0] bi);
        integer w;
        reg [255:0] r;
        begin for (w = 0; w < 8; w = w + 1) r[32*w +: 32] = h32(bi * 8 + w + 32'h2468_ACE1); pat = r; end
    endfunction

    localparam integer V_RD = 32'h00000, D_RD = 32'h04000, C_RD = 32'h0C000;
    localparam integer V_WR = 32'h10000, D_WR = 32'h11000, C_WR = 32'h12000;
    localparam integer WSZ = 4096, MEMB = 196608;
    reg [255:0] wref [0:3*WSZ-1];
    function automatic integer wix(input integer bi);
        begin
            if (bi >= V_WR && bi < V_WR + WSZ)      wix = bi - V_WR;
            else if (bi >= D_WR && bi < D_WR + WSZ) wix = WSZ + bi - D_WR;
            else if (bi >= C_WR && bi < C_WR + WSZ) wix = 2*WSZ + bi - C_WR;
            else wix = -1;
        end
    endfunction
    function automatic [255:0] ref_beat(input integer bi);
        integer ix;
        begin ix = wix(bi); ref_beat = (ix >= 0) ? wref[ix] : pat(bi); end
    endfunction
    task automatic ref_wr(input integer bi, input [255:0] d, input [31:0] be);   // be: 1 = byte written
        integer ix, b;
        reg [255:0] cur;
        begin
            ix = wix(bi);
            if (ix < 0) begin errors = errors + 1; $display("TB ERROR: reference write outside the write regions %0h", bi); end
            else begin
                cur = wref[ix];
                for (b = 0; b < 32; b = b + 1) if (be[b]) cur[8*b +: 8] = d[8*b +: 8];
                wref[ix] = cur;
            end
        end
    endtask

    // ------------------------------------------------------------------ DUT and model
    reg          vfb_cmd_en = 0;
    wire         vfb_cmd_ready;
    reg  [2:0]   vfb_cmd = 0;
    reg  [28:0]  vfb_addr = 0;
    reg          vfb_wr_data_en = 0;
    wire         vfb_wr_data_rdy;
    reg  [255:0] vfb_wr_data = 0;
    reg  [31:0]  vfb_wr_data_mask = 0;
    wire         vfb_rd_data_valid, vfb_rd_data_end;
    wire [255:0] vfb_rd_data;

    reg          dma_desc_we = 0;
    reg  [7:0]   dma_desc_idx = 0;
    reg  [63:0]  dma_desc_data = 0;
    reg          dma_start_valid = 0, dma_start_ch = 0;
    reg  [7:0]   dma_start_idx = 0;
    wire         dma_ld_valid, dma_ld_last;
    reg          dma_ld_ready = 1'b1;
    wire [255:0] dma_ld_data;
    reg          dma_st_valid = 0;
    wire         dma_st_ready;
    reg  [255:0] dma_st_data = 0;
    wire         dma_ch2_busy, dma_ch2_done, dma_ch2_error, dma_ch3_busy, dma_ch3_done, dma_ch3_error;
    wire         dma_irq_done, dma_irq_error;
    wire [31:0]  dma_status;

    reg          hsel = 0, hwrite = 0;
    reg  [31:0]  haddr = 0;
    reg  [1:0]   htrans = 0;
    reg  [2:0]   hsize = 3'b010, hburst = 0;
    reg  [3:0]   hprot = 0;
    reg  [63:0]  hwdata = 0;
    wire [63:0]  hrdata;
    wire         hready, hresp;

    wire [2:0]   mi_cmd;
    wire         mi_cmd_en, mi_cmd_ready, mi_wr_data_rdy, mi_wr_data_en, mi_wr_data_end, mi_rd_data_valid, mi_rd_data_end, mi_burst;
    wire [28:0]  mi_addr;
    wire [255:0] mi_wr_data, mi_rd_data;
    wire [31:0]  mi_wr_data_mask;
    wire [4:0]   client_busy;
    wire [39:0]  client_credit;
    wire [4:0]   sub_err;

    eits_p10_ddr_subsys u_dut (
        .clk(clk), .rst_n(rst_n),
        .vfb_cmd_en(vfb_cmd_en), .vfb_cmd_ready(vfb_cmd_ready), .vfb_cmd(vfb_cmd), .vfb_addr(vfb_addr),
        .vfb_wr_data_en(vfb_wr_data_en), .vfb_wr_data_rdy(vfb_wr_data_rdy), .vfb_wr_data(vfb_wr_data),
        .vfb_wr_data_mask(vfb_wr_data_mask), .vfb_rd_data_valid(vfb_rd_data_valid),
        .vfb_rd_data(vfb_rd_data), .vfb_rd_data_end(vfb_rd_data_end),
        .dma_desc_we(dma_desc_we), .dma_desc_idx(dma_desc_idx), .dma_desc_data(dma_desc_data),
        .dma_start_valid(dma_start_valid), .dma_start_ch(dma_start_ch), .dma_start_idx(dma_start_idx),
        .dma_ld_valid(dma_ld_valid), .dma_ld_ready(dma_ld_ready), .dma_ld_data(dma_ld_data), .dma_ld_last(dma_ld_last),
        .dma_st_valid(dma_st_valid), .dma_st_ready(dma_st_ready), .dma_st_data(dma_st_data),
        .dma_ch2_busy(dma_ch2_busy), .dma_ch2_done(dma_ch2_done), .dma_ch2_error(dma_ch2_error),
        .dma_ch3_busy(dma_ch3_busy), .dma_ch3_done(dma_ch3_done), .dma_ch3_error(dma_ch3_error),
        .dma_irq_done(dma_irq_done), .dma_irq_error(dma_irq_error), .dma_status(dma_status),
        .hclk(hclk), .hresetn(hresetn), .hsel(hsel), .haddr(haddr), .htrans(htrans), .hwrite(hwrite),
        .hsize(hsize), .hburst(hburst), .hprot(hprot), .hwdata(hwdata),
        .hrdata(hrdata), .hready(hready), .hresp(hresp),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr), .mi_cmd_ready(mi_cmd_ready),
        .mi_wr_data_rdy(mi_wr_data_rdy), .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
        .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end),
        .mi_burst(mi_burst), .client_busy(client_busy), .client_credit(client_credit), .err(sub_err));

    defparam u_dut.u_dma.TIMEOUT = 16'd600;          // shortened DMA watchdog (default 4096) so S10 stays short

    ddr3_native_model #(.SEED(32'h1BAD_B002), .P_CMD(200), .P_DATA(200), .LAT_MIN(9), .LAT_MAX(21),
                        .REF_PERIOD(780), .REF_LEN(26), .MEM_BEATS(196608)) u_model (
        .clk(clk), .rst_n(rst_n),
        .cmd(mi_cmd), .cmd_en(mi_cmd_en), .addr(mi_addr), .cmd_ready(mi_cmd_ready),
        .wr_data_rdy(mi_wr_data_rdy), .wr_data(mi_wr_data), .wr_data_en(mi_wr_data_en),
        .wr_data_end(mi_wr_data_end), .wr_data_mask(mi_wr_data_mask),
        .rd_data(mi_rd_data), .rd_data_valid(mi_rd_data_valid), .rd_data_end(mi_rd_data_end));

    task automatic set_model(input integer pc, input integer pd, input integer lmin, input integer lmax,
                             input integer refresh_on, input integer md);
        begin
            u_model.p_cmd = pc; u_model.p_data = pd; u_model.lat_min = lmin; u_model.lat_max = lmax;
            u_model.ref_on = (refresh_on != 0); u_model.mode = md;
        end
    endtask

    // ------------------------------------------------------------------ native bus protocol monitor
    reg m_cmd_pend = 0, m_dat_pend = 0;
    reg [2:0] m_cmd_q; reg [28:0] m_addr_q; reg [255:0] m_data_q; reg [31:0] m_mask_q;
    integer n_nat_rd = 0, n_nat_wr = 0, t_first = -1, t_last = -1;
    always @(posedge clk) begin
        if (rst_n) begin
            if (mi_cmd_en) begin
                check(mi_cmd[2:1] === 2'b00, "native cmd outside {0,1}");
                check(mi_addr[2:0] === 3'b000, "native addr not beat aligned");
            end
            check(mi_wr_data_end === mi_wr_data_en, "wr_data_end != wr_data_en");
            check(mi_burst === 1'b1, "mi_burst held 1");
            if (m_cmd_pend) check(mi_cmd_en && mi_cmd === m_cmd_q && mi_addr === m_addr_q, "command held until accepted");
            if (m_dat_pend) check(mi_wr_data_en && mi_wr_data === m_data_q && mi_wr_data_mask === m_mask_q, "write data held until accepted");
            m_cmd_pend <= mi_cmd_en && !mi_cmd_ready; m_cmd_q <= mi_cmd; m_addr_q <= mi_addr;
            m_dat_pend <= mi_wr_data_en && !mi_wr_data_rdy; m_data_q <= mi_wr_data; m_mask_q <= mi_wr_data_mask;
            if (mi_cmd_en && mi_cmd_ready) begin
                if (mi_cmd == 3'b000) n_nat_wr = n_nat_wr + 1; else n_nat_rd = n_nat_rd + 1;
                if (t_first < 0) t_first = cyc;
                t_last = cyc;
            end
        end else begin
            m_cmd_pend <= 1'b0; m_dat_pend <= 1'b0;
        end
    end

    // ------------------------------------------------------------------ memory helpers
    task automatic init_mem;
        integer bi;
        begin
            for (bi = 0; bi < MEMB; bi = bi + 1) u_model.mem[bi] = pat(bi);
            for (bi = 0; bi < WSZ; bi = bi + 1) begin
                wref[bi] = pat(V_WR + bi); wref[WSZ + bi] = pat(D_WR + bi); wref[2*WSZ + bi] = pat(C_WR + bi);
            end
        end
    endtask
    task automatic init_wr_regions;
        integer bi;
        begin
            for (bi = 0; bi < WSZ; bi = bi + 1) begin
                u_model.mem[V_WR + bi] = pat(V_WR + bi); wref[bi] = pat(V_WR + bi);
                u_model.mem[D_WR + bi] = pat(D_WR + bi); wref[WSZ + bi] = pat(D_WR + bi);
                u_model.mem[C_WR + bi] = pat(C_WR + bi); wref[2*WSZ + bi] = pat(C_WR + bi);
            end
        end
    endtask
    task automatic check_mem(input [8*24-1:0] what);
        integer bi, bad;
        begin
            bad = 0;
            for (bi = V_WR; bi < C_WR + WSZ; bi = bi + 1) begin
                if (wix(bi) >= 0 && u_model.mem[bi] !== wref[wix(bi)]) begin
                    bad = bad + 1;
                    if (bad <= 3) $display("MEM MISMATCH (%0s) beat=%0h got=%064h exp=%064h", what, bi, u_model.mem[bi], wref[wix(bi)]);
                end
            end
            for (bi = 0; bi < V_WR; bi = bi + 211) if (u_model.mem[bi] !== pat(bi)) bad = bad + 1;
            checks = checks + 1;
            if (bad != 0) begin errors = errors + 1; $display("FAIL: memory compare (%0s) %0d beats differ", what, bad); end
        end
    endtask
    task automatic check_clean;
        begin
            check(u_model.n_bad_cmd == 0 && u_model.n_oob == 0 && u_model.n_misal == 0 && u_model.n_end_bad == 0 &&
                  u_model.n_wc_over == 0 && u_model.n_wd_over == 0, "native model protocol counters clean");
            check(sub_err[3:0] === 4'd0, "arbiter sticky flags clean");
            check(sub_err[4] === 1'b0, "no invalid VFB command");
        end
    endtask

    // ------------------------------------------------------------------ VFB native master tasks
    // write: command and data are independent handshakes; mode 0 same cycle, 1 data first (command `dly` cycles
    // later), 2 command first (data `dly` cycles later).  Each channel is held until the DUT accepted it.
    task automatic vfb_write(input [28:0] word_addr, input [255:0] d, input [31:0] native_mask, input integer mode, input integer dly);
        reg cmd_acc, dat_acc;
        integer t, show_cmd, show_dat;
        begin
            ref_wr(word_addr[28:3], d, ~native_mask);                    // reference: native mask 1 = byte not written
            cmd_acc = 1'b0; dat_acc = 1'b0; t = 0;
            show_cmd = (mode == 1) ? dly : 0;
            show_dat = (mode == 2) ? dly : 0;
            while (!(cmd_acc && dat_acc) && t < 5000) begin
                if (t == show_cmd) begin vfb_cmd_en <= 1'b1; vfb_cmd <= 3'b000; vfb_addr <= word_addr; end
                if (t == show_dat) begin vfb_wr_data_en <= 1'b1; vfb_wr_data <= d; vfb_wr_data_mask <= native_mask; end
                @(posedge clk);
                if (vfb_cmd_en && vfb_cmd_ready) begin cmd_acc = 1'b1; vfb_cmd_en <= 1'b0; end
                if (vfb_wr_data_en && vfb_wr_data_rdy) begin dat_acc = 1'b1; vfb_wr_data_en <= 1'b0; end
                t = t + 1;
            end
            check(t < 5000, "VFB write handshakes complete");
        end
    endtask
    // read: issue the command, collect the single response beat
    task automatic vfb_read(input [28:0] word_addr, input [255:0] expd);
        integer guard;
        begin
            vfb_cmd_en <= 1'b1; vfb_cmd <= 3'b001; vfb_addr <= word_addr;
            @(posedge clk);
            guard = 0;
            while (!vfb_cmd_ready && guard < 5000) begin @(posedge clk); guard = guard + 1; end
            vfb_cmd_en <= 1'b0;
            guard = 0;
            @(posedge clk);
            while (!vfb_rd_data_valid && guard < 5000) begin @(posedge clk); guard = guard + 1; end
            check(guard < 5000, "VFB read data returns");
            check(vfb_rd_data === expd, "VFB read data matches the reference");
            check(vfb_rd_data_end === 1'b1, "vfb_rd_data_end == vfb_rd_data_valid");
        end
    endtask
    always @(posedge clk) if (rst_n) check(vfb_rd_data_end === vfb_rd_data_valid, "vfb_rd_data_end tracks vfb_rd_data_valid in every cycle");

    // ------------------------------------------------------------------ DMA tasks
    task automatic dma_desc(input [7:0] idx, input [31:0] addr, input [15:0] len, input [7:0] flags, input [7:0] nxt);
        begin
            @(negedge clk); dma_desc_we = 1; dma_desc_idx = idx; dma_desc_data = {nxt, flags, len, addr};
            @(negedge clk); dma_desc_we = 0;
        end
    endtask
    task automatic dma_start(input ch, input [7:0] idx);
        begin
            @(negedge clk); dma_start_valid = 1; dma_start_ch = ch; dma_start_idx = idx;
            @(negedge clk); dma_start_valid = 0;
        end
    endtask
    // dma_status layout: [5:0] flags, [8:6] ch2 state, [12:10] ch3 state, [17:14] ld level, [21:18] st level
    always @(posedge clk) if (rst_n) check(dma_status[17:14] <= 4'd8 && dma_status[21:18] <= 4'd8 && dma_status[31:22] === 10'd0 &&
                                           dma_status[9] === 1'b0 && dma_status[13] === 1'b0, "dma_status layout and FIFO levels within 0..8");
    integer irq_done_cnt = 0, irq_err_cnt = 0;
    always @(posedge clk) begin
        if (dma_irq_done) irq_done_cnt = irq_done_cnt + 1;
        if (dma_irq_error) irq_err_cnt = irq_err_cnt + 1;
    end
    // consume `beats` beats of the read stream starting at byte address `a` (several descriptors back to back)
    integer ld_stall_pct = 0;
    integer ld_count = 0;
    task automatic dma_consume(input integer beats, input [31:0] a, input integer last_every);
        integer n, guard;
        reg [31:0] r;
        begin
            n = 0; guard = 0;
            while (n < beats && guard < 200000) begin
                rnd(r);
                dma_ld_ready <= ((r[15:8] % 100) >= ld_stall_pct);
                @(posedge clk);
                guard = guard + 1;
                if (dma_ld_valid && dma_ld_ready) begin
                    check(dma_ld_data === pat(a[31:5] + n) || (wix(a[31:5] + n) >= 0), "DMA read data matches the reference");
                    if (wix(a[31:5] + n) >= 0) check(dma_ld_data === wref[wix(a[31:5] + n)], "DMA read data matches the written reference");
                    if (last_every > 0) check(dma_ld_last === (((n + 1) % last_every) == 0), "ld_last marks the end of each descriptor");
                    n = n + 1; ld_count = ld_count + 1;
                end
            end
            check(guard < 200000, "DMA read stream completes");
            dma_ld_ready <= 1'b1;
        end
    endtask
    integer st_gap_pct = 0;
    task automatic dma_feed(input integer beats, input [31:0] a);
        integer n, guard;
        reg [31:0] r;
        reg [255:0] d;
        begin
            n = 0; guard = 0;
            while (n < beats && guard < 200000) begin
                rnd(r);
                if ((r[15:8] % 100) < st_gap_pct) begin
                    dma_st_valid <= 1'b0; @(posedge clk); guard = guard + 1;
                end else begin
                    d = {h32(a[31:5] + n + 32'h7000), h32(a[31:5] + n + 32'h7001), h32(a[31:5] + n + 32'h7002), h32(a[31:5] + n + 32'h7003),
                         h32(a[31:5] + n + 32'h7004), h32(a[31:5] + n + 32'h7005), h32(a[31:5] + n + 32'h7006), h32(a[31:5] + n + 32'h7007)};
                    dma_st_valid <= 1'b1; dma_st_data <= d;
                    @(posedge clk); guard = guard + 1;
                    while (!dma_st_ready && guard < 200000) begin @(posedge clk); guard = guard + 1; end
                    ref_wr(a[31:5] + n, d, 32'hFFFF_FFFF);
                    n = n + 1;
                    dma_st_valid <= 1'b0;
                end
            end
            dma_st_valid <= 1'b0;
            check(guard < 200000, "DMA write stream feeds");
        end
    endtask
    // the data of a finished write descriptor chain must already be in the DDR when `busy` falls
    task automatic check_dwr_now(input [8*24-1:0] what);
        integer bi, bad;
        begin
            bad = 0;
            for (bi = D_WR; bi < D_WR + WSZ; bi = bi + 1) if (u_model.mem[bi] !== wref[WSZ + bi - D_WR]) bad = bad + 1;
            checks = checks + 1;
            if (bad != 0) begin errors = errors + 1; $display("FAIL: DMA write done before its data reached the DDR (%0s): %0d beats differ", what, bad); end
        end
    endtask
    task automatic wait_ch(input ch, input integer max_cycles);
        integer t;
        begin
            t = 0;
            while ((ch ? dma_ch3_busy : dma_ch2_busy) && t < max_cycles) begin @(posedge clk); t = t + 1; end
            check(t < max_cycles, "DMA channel finishes");
        end
    endtask

    // ------------------------------------------------------------------ AHB master tasks (one transfer at a time)
    task automatic ahb_xfer(input [31:0] a, input wr, input [2:0] sz, input [63:0] wd, output [63:0] rd, output err);
        integer g;
        begin
            @(negedge hclk);
            hsel = 1; haddr = a; htrans = 2'b10; hwrite = wr; hsize = sz; hburst = 3'b000; hprot = 4'd0;
            @(posedge hclk);                       // address phase accepted at this edge (hready is 1 while idle)
            hsel <= 1'b0; htrans <= 2'b00; hwdata <= wd;
            @(posedge hclk);                       // first edge of the data phase
            g = 0;
            while (!hready && g < 4000) begin @(posedge hclk); g = g + 1; end
            rd = hrdata; err = hresp;
            check(g < 4000, "AHB transfer completes");
            if (hresp) check(g >= 1, "AHB ERROR has a first cycle with hready low");
        end
    endtask
    function automatic [63:0] ahb_lane(input [255:0] beat, input [2:0] sz, input [31:0] a);
        reg [63:0] d64; reg [31:0] w32;
        begin
            d64 = beat >> (64 * a[4:3]); w32 = beat >> (32 * a[4:2]);
            ahb_lane = (sz == 3'b011) ? d64 : (a[2] ? {w32, 32'd0} : {32'd0, w32});
        end
    endfunction
    task automatic ahb_write_ref(input [31:0] a, input [2:0] sz, input [63:0] wd);
        reg [31:0] be;
        begin
            be = (sz == 3'b011) ? (32'h0000_00FF << {a[4:3], 3'b000}) : (32'h0000_000F << {a[4:2], 2'b00});
            ref_wr(a[31:5], {4{wd}}, be);
        end
    endtask
    task automatic cpu_wr(input [31:0] a, input [2:0] sz, input [63:0] wd);
        reg [63:0] rd; reg e;
        begin ahb_xfer(a, 1'b1, sz, wd, rd, e); check(e === 1'b0, "CPU write OKAY"); ahb_write_ref(a, sz, wd); end
    endtask
    task automatic cpu_rd(input [31:0] a, input [2:0] sz);
        reg [63:0] rd; reg e;
        begin
            ahb_xfer(a, 1'b0, sz, 64'd0, rd, e);
            check(e === 1'b0, "CPU read OKAY");
            check(rd === ahb_lane(ref_beat(a[31:5]), sz, a), "CPU read data/lane matches the reference");
        end
    endtask

    // ================================================================== test sequence
    reg stop_feed = 1'b0;
    integer i, j, k, n, t0, t1, guard;
    reg [31:0] r;
    reg [255:0] d;
    reg [63:0] rd64;
    reg e;
    initial begin
        #1;
        if (!$value$plusargs("SEEDX=%d", seed_x)) seed_x = 0;
        rng = rng ^ seed_x[31:0];
        init_mem;
        repeat (6) @(posedge clk);
        rst_n = 1'b1; hresetn = 1'b1;
        repeat (60) @(posedge clk);

        // =========== S1: VFB native port - command / data skew, native masks, read back
        $display("S1 VFB native commands");
        for (i = 0; i < 40; i = i + 1) begin
            rnd(r);
            d = pat(32'hABC00 + i);
            case (i % 8)
                0: r = 32'h0000_0000;                          // full beat
                1: r = 32'hFFFF_FFFF;                          // nothing written
                2: r = ~(32'h1 << (i % 32));                   // a single byte written
                3: r = 32'hAAAA_AAAA;
                4: r = 32'h5555_5555;
                5: r = 32'h0000_FFFF;                          // upper half written
                6: r = 32'hFFFF_0000;
                default: r = r;
            endcase
            vfb_write(((V_WR + i) << 3), d, r, i % 3, 1 + (i % 6));
        end
        for (i = 0; i < 40; i = i + 1) vfb_read(((V_WR + i) << 3), wref[i]);
        for (i = 0; i < 20; i = i + 1) vfb_read(((V_RD + 3 * i) << 3), pat(V_RD + 3 * i));
        repeat (30) @(posedge clk);
        check_mem("S1");
        check_clean;

        // =========== S2: VFB invalid command is swallowed and flagged, valid traffic continues
        $display("S2 VFB invalid command");
        @(negedge clk); vfb_cmd_en = 1; vfb_cmd = 3'b101; vfb_addr = 29'd0;
        @(posedge clk); guard = 0;
        while (!vfb_cmd_ready && guard < 50) begin @(posedge clk); guard = guard + 1; end
        check(guard < 50, "invalid VFB command does not hang the port");
        @(negedge clk); vfb_cmd_en = 0; vfb_cmd = 0;
        repeat (5) @(posedge clk);
        check(sub_err[4] === 1'b1, "invalid VFB command is flagged");
        vfb_read(((V_RD + 9) << 3), pat(V_RD + 9));
        // the flag is sticky: it is cleared by reset only; reset below

        // =========== S3: DMA read channel - single, chained, flags, stalls
        $display("S3 DMA read");
        rst_n = 1'b0; hresetn = 1'b0; repeat (4) @(posedge clk); rst_n = 1'b1; hresetn = 1'b1; repeat (60) @(posedge clk);
        init_mem;
        dma_desc(8'd0, (D_RD + 100) * 32, 16'd1, 8'h06, 8'hFF);          // read, last, irq, 1 beat
        dma_desc(8'd1, (D_RD + 200) * 32, 16'd8, 8'h04, 8'hFF);          // read, irq, 8 beats
        dma_desc(8'd2, (D_RD + 300) * 32, 16'd13, 8'h04, 8'd3);          // chained: 13 beats
        dma_desc(8'd3, (D_RD + 400) * 32, 16'd70, 8'h00, 8'd4);          //          70 beats, no irq flag
        dma_desc(8'd4, (D_RD + 600) * 32, 16'd200, 8'h06, 8'hFF);        //          200 beats, last
        irq_done_cnt = 0;
        dma_start(1'b0, 8'd0);
        dma_consume(1, (D_RD + 100) * 32, 1);
        wait_ch(1'b0, 2000);
        check(dma_ch2_done === 1'b1 && dma_ch2_error === 1'b0 && dma_ch2_busy === 1'b0, "S3 single descriptor done");
        check(irq_done_cnt == 1, "S3 irq_done pulses once for flag irq");
        dma_start(1'b0, 8'd1);
        dma_consume(8, (D_RD + 200) * 32, 8);
        wait_ch(1'b0, 2000);
        check(dma_ch2_done === 1'b1, "S3 8-beat descriptor done");
        ld_stall_pct = 0;
        dma_start(1'b0, 8'd2);                                           // chain 2 -> 3 -> 4
        fork
            begin dma_consume(13, (D_RD + 300) * 32, 13); dma_consume(70, (D_RD + 400) * 32, 70); dma_consume(200, (D_RD + 600) * 32, 200); end
        join
        wait_ch(1'b0, 4000);
        check(dma_ch2_done === 1'b1 && dma_ch2_error === 1'b0, "S3 chained descriptors done");
        check(irq_done_cnt == 1 + 1 + 2, "S3 irq_done once per descriptor with the irq flag (the no-irq descriptor stays silent)");
        // the same chain with a stalling consumer (backpressure through ld FIFO and the arbiter response FIFO)
        ld_stall_pct = 80;
        dma_start(1'b0, 8'd2);
        dma_consume(13, (D_RD + 300) * 32, 13); dma_consume(70, (D_RD + 400) * 32, 70); dma_consume(200, (D_RD + 600) * 32, 200);
        wait_ch(1'b0, 40000);
        check(dma_ch2_done === 1'b1 && dma_ch2_error === 1'b0, "S3 chain with consumer stalls done");
        ld_stall_pct = 0;
        check_clean;

        // =========== S4: DMA write channel
        $display("S4 DMA write");
        dma_desc(8'd10, D_WR * 32, 16'd1, 8'h07, 8'hFF);                 // write, last, irq
        dma_desc(8'd11, (D_WR + 8) * 32, 16'd8, 8'h05, 8'hFF);
        dma_desc(8'd12, (D_WR + 32) * 32, 16'd13, 8'h01, 8'd13);
        dma_desc(8'd13, (D_WR + 64) * 32, 16'd70, 8'h01, 8'd14);
        dma_desc(8'd14, (D_WR + 200) * 32, 16'd129, 8'h05, 8'hFF);
        irq_done_cnt = 0;
        dma_start(1'b1, 8'd10);
        dma_feed(1, D_WR * 32);
        wait_ch(1'b1, 4000);
        check_dwr_now("S4 single");
        check(dma_ch3_done === 1'b1 && dma_ch3_error === 1'b0, "S4 single write descriptor done");
        dma_start(1'b1, 8'd11);
        dma_feed(8, (D_WR + 8) * 32);
        wait_ch(1'b1, 4000);
        st_gap_pct = 0;
        dma_start(1'b1, 8'd12);
        fork
            begin dma_feed(13, (D_WR + 32) * 32); dma_feed(70, (D_WR + 64) * 32); dma_feed(129, (D_WR + 200) * 32); end
        join
        wait_ch(1'b1, 8000);
        check_dwr_now("S4 chain");
        check(dma_ch3_done === 1'b1 && dma_ch3_error === 1'b0, "S4 chained write descriptors done");
        check(irq_done_cnt == 3, "S4 irq_done once per irq descriptor (descriptors 10, 11 and 14)");
        st_gap_pct = 60;                                                  // slow, bursty producer
        dma_start(1'b1, 8'd12);
        dma_feed(13, (D_WR + 32) * 32); dma_feed(70, (D_WR + 64) * 32); dma_feed(129, (D_WR + 200) * 32);
        st_gap_pct = 0;
        wait_ch(1'b1, 40000);
        check(dma_ch3_done === 1'b1 && dma_ch3_error === 1'b0, "S4 chain with a slow producer done");
        repeat (30) @(posedge clk);
        check_mem("S4");
        check_clean;

        // =========== S5: DMA descriptor errors, restart after an error, dma_status layout
        $display("S5 DMA errors");
        dma_desc(8'd20, (D_RD + 5) * 32 + 16, 16'd8, 8'h04, 8'hFF);       // unaligned
        dma_desc(8'd21, (D_RD + 5) * 32, 16'd0, 8'h04, 8'hFF);            // zero length
        dma_desc(8'd22, (D_RD + 5) * 32, 16'd4, 8'h05, 8'hFF);            // write descriptor on the read channel
        dma_desc(8'd23, (D_RD + 5) * 32, 16'd4, 8'h04, 8'hFF);            // good
        dma_desc(8'd24, (D_WR + 5) * 32, 16'd4, 8'h04, 8'hFF);            // read descriptor on the write channel
        irq_err_cnt = 0;
        for (k = 20; k <= 22; k = k + 1) begin
            dma_start(1'b0, k[7:0]);
            repeat (20) @(posedge clk);
            check(dma_ch2_error === 1'b1 && dma_ch2_busy === 1'b0, "S5 read-channel descriptor error");
        end
        dma_start(1'b0, 8'd200);                                           // never written
        repeat (20) @(posedge clk);
        check(dma_ch2_error === 1'b1, "S5 unwritten descriptor is an error");
        dma_start(1'b1, 8'd24);
        repeat (20) @(posedge clk);
        check(dma_ch3_error === 1'b1 && dma_ch3_busy === 1'b0, "S5 write-channel direction error");
        check(irq_err_cnt == 5, "S5 irq_error once per erroneous start");
        check(dma_status[0] === dma_ch2_busy && dma_status[1] === dma_ch2_done && dma_status[2] === dma_ch2_error &&
              dma_status[3] === dma_ch3_busy && dma_status[4] === dma_ch3_done && dma_status[5] === dma_ch3_error,
              "S5 dma_status flag bits");
        dma_start(1'b0, 8'd23);                                            // the channel restarts after an error
        dma_consume(4, (D_RD + 5) * 32, 4);
        wait_ch(1'b0, 2000);
        check(dma_ch2_done === 1'b1 && dma_ch2_error === 1'b0, "S5 restart after an error");

        // =========== S6: sequential DMA throughput, ideal IP (ready always, refresh off, latency 16)
        $display("S6 DMA throughput");
        set_model(256, 256, 16, 16, 0, 0);
        dma_desc(8'd30, (D_RD + 1000) * 32, 16'd256, 8'h06, 8'hFF);
        dma_desc(8'd31, (D_WR + 1000) * 32, 16'd256, 8'h07, 8'hFF);
        t_first = -1;
        dma_start(1'b0, 8'd30);
        t0 = cyc;
        n = 0;
        while (n < 256) begin
            @(posedge clk);
            if (dma_ld_valid && dma_ld_ready) n = n + 1;
        end
        t1 = cyc;
        $display("MEASURE DMA read: 256 beats in %0d cycles from start (read latency 16) => %0d.%02d cycles/beat; native span %0d",
                 t1 - t0, (t1 - t0) / 256, ((t1 - t0) * 100 / 256) % 100, t_last - t_first + 1);
        check((t1 - t0) < 256 + 60, "S6 DMA read sustains about one beat per cycle through the 8-beat ld FIFO");
        wait_ch(1'b0, 2000);
        t_first = -1;
        dma_start(1'b1, 8'd31);
        t0 = cyc;
        dma_feed(256, (D_WR + 1000) * 32);
        wait_ch(1'b1, 4000);
        t1 = cyc;
        $display("MEASURE DMA write: 256 beats in %0d cycles from start => %0d.%02d cycles/beat; native span %0d",
                 t1 - t0, (t1 - t0) / 256, ((t1 - t0) * 100 / 256) % 100, t_last - t_first + 1);
        check((t1 - t0) < 256 + 60, "S6 DMA write sustains about one beat per cycle");
        set_model(200, 200, 9, 21, 1, 0);
        check_mem("S6");
        check_clean;

        // =========== S7: CPU through the AHB bridge - 32/64-bit, lanes, byte masks, errors
        $display("S7 CPU AHB window");
        for (i = 0; i < 12; i = i + 1) begin
            rnd(r);
            cpu_wr((C_WR + 20 + i / 4) * 32 + (i % 4) * 8, 3'b011, {r, ~r});                  // 64-bit lanes
            cpu_wr((C_WR + 30 + i / 8) * 32 + (i % 8) * 4, 3'b010, {r ^ 32'h0F0F_0F0F, r});    // 32-bit lanes
        end
        for (i = 0; i < 12; i = i + 1) begin
            cpu_rd((C_WR + 20 + i / 4) * 32 + (i % 4) * 8, 3'b011);
            cpu_rd((C_WR + 30 + i / 8) * 32 + (i % 8) * 4, 3'b010);
            cpu_rd((C_WR + 30 + i / 8) * 32 + (i % 4) * 8, 3'b011);
        end
        for (i = 0; i < 8; i = i + 1) cpu_rd((C_RD + 7 * i) * 32 + (i % 8) * 4, 3'b010);       // read-only area, every word lane
        ahb_xfer((C_WR + 40) * 32 + 2, 1'b1, 3'b010, 64'd5, rd64, e); check(e === 1'b1, "S7 misaligned word write -> ERROR");
        ahb_xfer((C_WR + 40) * 32 + 4, 1'b0, 3'b011, 64'd0, rd64, e); check(e === 1'b1, "S7 misaligned dword read -> ERROR");
        ahb_xfer((C_WR + 40) * 32 + 1, 1'b0, 3'b000, 64'd0, rd64, e); check(e === 1'b1, "S7 byte access -> ERROR");
        ahb_xfer((C_WR + 40) * 32 + 2, 1'b0, 3'b001, 64'd0, rd64, e); check(e === 1'b1, "S7 halfword access -> ERROR");
        repeat (30) @(posedge clk);
        check_mem("S7");
        check_clean;

        // =========== S8: everything at once, random, with a chaotic IP and back-pressure everywhere
        $display("S8 concurrent random traffic");
        init_wr_regions;
        for (k = 0; k < 3; k = k + 1) begin
            rng = (32'hC0DE1234 + k * 977) ^ seed_x[31:0];
            set_model(200 - 40 * k, 200 - 40 * k, 9, 21 + 6 * k, 1, 0);
            ld_stall_pct = 30 * k; st_gap_pct = 20 * k;
            dma_desc(8'd40, (D_RD + 2000) * 32, 16'd333, 8'h04, 8'd41);
            dma_desc(8'd41, (D_RD + 3000) * 32, 16'd129, 8'h04, 8'd42);
            dma_desc(8'd42, (D_RD + 3500) * 32, 16'd64, 8'h06, 8'hFF);
            dma_desc(8'd43, (D_WR + 2000) * 32, 16'd250, 8'h01, 8'd44);
            dma_desc(8'd44, (D_WR + 2300) * 32, 16'd140, 8'h05, 8'hFF);
            dma_start(1'b0, 8'd40);
            dma_start(1'b1, 8'd43);
            fork
                begin : vfb_gen
                    integer q;
                    reg [31:0] rr;
                    for (q = 0; q < 160; q = q + 1) begin
                        rnd(rr);
                        if (rr[0]) vfb_write(((V_WR + (rr[15:4] % WSZ)) << 3), {8{rr ^ q}}, (rr[19:16] == 0) ? rr : 32'd0, rr[21:20] % 3, rr[25:22] % 6);
                        else       vfb_read(((V_RD + (rr[19:4] % 16384)) << 3), pat(V_RD + (rr[19:4] % 16384)));
                        repeat (rr[27:26]) @(posedge clk);
                    end
                end
                begin : dma_rd_gen
                    dma_consume(333, (D_RD + 2000) * 32, 333); dma_consume(129, (D_RD + 3000) * 32, 129); dma_consume(64, (D_RD + 3500) * 32, 64);
                    wait_ch(1'b0, 100000);
                end
                begin : dma_wr_gen
                    dma_feed(250, (D_WR + 2000) * 32); dma_feed(140, (D_WR + 2300) * 32);
                    wait_ch(1'b1, 100000);
                end
                begin : cpu_gen
                    integer q;
                    reg [31:0] rr;
                    for (q = 0; q < 70; q = q + 1) begin
                        rnd(rr);
                        case (rr[2:0])
                            0, 1: cpu_wr((C_WR + (rr[15:4] % 1024)) * 32 + {rr[18:16], 2'b00}, 3'b010, {rr, ~rr});
                            2:    cpu_wr((C_WR + (rr[15:4] % 1024)) * 32 + {rr[17:16], 3'b000}, 3'b011, {~rr, rr});
                            3, 4: cpu_rd((C_WR + (rr[15:4] % 1024)) * 32 + {rr[18:16], 2'b00}, 3'b010);
                            default: cpu_rd((C_RD + (rr[19:4] % 8192)) * 32 + {rr[17:16], 3'b000}, 3'b011);
                        endcase
                    end
                end
            join
            ld_stall_pct = 0; st_gap_pct = 0;
            repeat (60) @(posedge clk);
            check(dma_ch2_done === 1'b1 && dma_ch3_done === 1'b1 && dma_ch2_error === 1'b0 && dma_ch3_error === 1'b0, "S8 both DMA channels done");
            check(client_busy === 5'd0, "S8 all clients idle at the end");
            check_mem("S8");
            check_clean;
        end
        set_model(200, 200, 9, 21, 1, 0);

        // =========== S9: both resets in the middle of traffic, then a clean restart
        $display("S9 reset in flight");
        for (k = 0; k < 4; k = k + 1) begin
            rng = (32'h1234ABCD + k * 7717) ^ seed_x[31:0];
            dma_desc(8'd50, (D_RD + 2000) * 32, 16'd400, 8'h04, 8'hFF);
            dma_desc(8'd51, (D_WR + 2000) * 32, 16'd400, 8'h05, 8'hFF);
            dma_start(1'b0, 8'd50);
            dma_start(1'b1, 8'd51);
            stop_feed = 1'b0;
            fork
                begin : killer
                    repeat (200 + 111 * k) @(posedge clk);
                    @(negedge clk); stop_feed = 1'b1; dma_st_valid = 1'b0; rst_n = 1'b0; hresetn = 1'b0;
                    repeat (3 + k) @(negedge clk);
                    rst_n = 1'b1; hresetn = 1'b1;
                end
                begin : feeder
                    integer q;
                    for (q = 0; q < 400 && !stop_feed; q = q + 1) begin
                        dma_st_valid <= 1'b1; dma_st_data <= {8{32'hDEAD0000 + q}};
                        @(posedge clk);
                        while (!dma_st_ready && !stop_feed) @(posedge clk);
                    end
                    dma_st_valid <= 1'b0;
                end
                begin : drain
                    integer q;
                    dma_ld_ready <= 1'b1;
                    for (q = 0; q < 700; q = q + 1) @(posedge clk);
                end
            join
            dma_st_valid <= 1'b0;
            repeat (60) @(posedge clk);
            check(dma_ch2_busy === 1'b0 && dma_ch3_busy === 1'b0, "S9 DMA idle after reset");
            check(dma_status[31:0] === 32'd0, "S9 dma_status cleared by reset");
            check(client_busy === 5'd0, "S9 clients idle after reset");
            check(dma_ld_valid === 1'b0, "S9 no stale read beat after reset");
            check(sub_err === 5'd0, "S9 sticky flags cleared by reset");
            init_mem;
            // clean restart
            dma_desc(8'd52, (D_RD + 100) * 32, 16'd20, 8'h06, 8'hFF);
            dma_start(1'b0, 8'd52);
            dma_consume(20, (D_RD + 100) * 32, 20);
            wait_ch(1'b0, 4000);
            vfb_write(((V_WR + 3) << 3), pat(32'h5A5A), 32'd0, 0, 0);
            vfb_read(((V_WR + 3) << 3), wref[3]);
            cpu_wr((C_WR + 7) * 32 + 8, 3'b011, 64'h0123_4567_89AB_CDEF);
            cpu_rd((C_WR + 7) * 32 + 8, 3'b011);
            repeat (20) @(posedge clk);
            check_mem("S9");
            check_clean;
        end

        // =========== S10: DMA watchdog.  The IP stops answering: the read channel must raise its error, the late beats
        // of the aborted descriptor must be drained and ignored, and the next descriptor must see only its own data.
        $display("S10 DMA watchdog and stale beats");
        init_mem;
        dma_desc(8'd60, (D_RD + 700) * 32, 16'd40, 8'h04, 8'hFF);
        dma_desc(8'd61, (D_RD + 900) * 32, 16'd24, 8'h06, 8'hFF);
        irq_err_cnt = 0;
        u_model.stall_all = 1'b1;
        dma_start(1'b0, 8'd60);
        t0 = cyc;
        guard = 0;
        while (!dma_ch2_error && guard < 3000) begin @(posedge clk); guard = guard + 1; end
        $display("  watchdog: read channel error after %0d cycles (TIMEOUT = 600)", cyc - t0);
        check(dma_ch2_error === 1'b1 && dma_ch2_busy === 1'b0, "S10 stalled IP raises the read-channel error");
        check(cyc - t0 > 600 && cyc - t0 < 700, "S10 error comes after one watchdog period");
        check(irq_err_cnt == 1, "S10 irq_error pulses once");
        // release the IP and start the next descriptor at once: the late beats of descriptor 60 (up to a full
        // response FIFO) arrive while descriptor 61 is active and must be told apart by the generation tag
        u_model.stall_all = 1'b0;
        dma_start(1'b0, 8'd61);
        dma_consume(24, (D_RD + 900) * 32, 24);            // the stream must be exactly its own 24 beats
        wait_ch(1'b0, 4000);
        check(dma_ch2_done === 1'b1 && dma_ch2_error === 1'b0, "S10 next descriptor completes after the aborted one");
        repeat (300) @(posedge clk);
        check(dma_ld_valid === 1'b0, "S10 beats of the aborted descriptor were drained, none reached the stream");
        check(dma_status[17:14] === 4'd0, "S10 ld FIFO level (dma_status[17:14]) is 0 after the drain");
        repeat (100) @(posedge clk);
        check(dma_ld_valid === 1'b0, "S10 no extra beat after the next descriptor");
        check(client_busy === 5'd0, "S10 all clients idle");
        check(u_model.n_bad_cmd == 0 && u_model.n_oob == 0 && u_model.n_misal == 0, "S10 model clean");
        check(sub_err[3:0] === 4'd0, "S10 arbiter flags clean");

        $display("TB_P10_DDR: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin
        #300_000_000;
        $display("TB_P10_DDR: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $finish;
    end
endmodule
