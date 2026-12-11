`timescale 1ns/1ps
// tb_eits_p10_ahb64_rc - self-checking TB of eits_p10_ahb64_bridge_rc (read-combining CPU bridge, contract S3.6, D-20).
//
// Chain under test: pipelined AHB-Lite master model (hclk) -> eits_p10_ahb64_bridge_rc -> eits_p10_ddr_arb (client 4, the
// parameters of the hub) -> Verification/soc_sim/models/ddr3_native_model.v (dclk, instantiated unmodified).  hclk and dclk are
// unrelated clocks: periods and phase come from plusargs (+HP=<ns> +DP=<ns> +PH=<ns>, default 20 / 10 / 0).
//
// References (independent of the DUT):
//   * pat()/wref[] memory image; every read expects the value the reference holds when its address phase is accepted (program
//     order).  Writes by the CPU are the only writers, so with read combining the expectation stays exact (a write invalidates the
//     line); the engine-write tests update model AND reference at an explicit moment and state the expected (older) value of a hit.
//   * golden rule monitor: an independent re-implementation of hit rules (a), (b), (d) from the transfer history (writes, illegal
//     accesses and errors clear it) compared with the DUT decision rd_hit at EVERY accepted read; rule (c) uses the DUT age counter
//     (white-box), its boundary is forced (63 / 64 / 65) and its real expiry is measured black-box (hit after 30, miss after 100 cycles).
//   * native bus scoreboard: every legal CPU write must appear exactly once, in order, with the right beat, byte mask and data; every
//     native read must address the beat of the last accepted read or the next one (prefetch); model protocol counters stay clean.
// Plusargs: +SEEDX=<n> xors n into the random seeds.  Verdict line: TB_P10_AHBRC: PASS checks=N errors=0 | FAIL ...
module tb_eits_p10_ahb64_rc;
    // ------------------------------------------------------------------ clocks and resets
    real hp, dp, ph;
    reg hclk = 1'b0, dclk = 1'b0;
    initial begin
        if (!$value$plusargs("HP=%f", hp)) hp = 20.0;
        if (!$value$plusargs("DP=%f", dp)) dp = 10.0;
        if (!$value$plusargs("PH=%f", ph)) ph = 0.0;
        fork
            begin forever #(dp / 2.0) dclk = ~dclk; end
            begin #(ph); forever #(hp / 2.0) hclk = ~hclk; end
        join
    end
    reg hresetn = 1'b0, drst_n = 1'b0;
    integer hcyc = 0, dcyc = 0;
    always @(posedge hclk) hcyc <= hcyc + 1;
    always @(posedge dclk) dcyc <= dcyc + 1;

    integer checks = 0, errors = 0;
    task automatic check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; if (errors < 40) $display("FAIL: %0s at hcyc=%0d", msg, hcyc); end
        end
    endtask

    integer seed_x = 0;
    reg [31:0] rng = 32'h2B7E1516;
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
        begin for (w = 0; w < 8; w = w + 1) r[32*w +: 32] = h32(bi * 8 + w + 32'h0C0F_FEE1); pat = r; end
    endfunction

    // CPU test window: beats [WB, WB + WSZ); everything else of the model window reads pat()
    localparam integer MEMB = 196608;
    localparam integer WB   = 32'h10000;
    localparam integer WSZ  = 1024;
    reg [255:0] wref [0:WSZ-1];
    function automatic [255:0] ref_beat(input integer bi);
        begin ref_beat = (bi >= WB && bi < WB + WSZ) ? wref[bi - WB] : pat(bi); end
    endfunction

    // ------------------------------------------------------------------ DUT chain
    reg         rc_en = 1'b1, rd_ahead = 1'b0;
    reg         hsel = 1'b0;
    reg  [31:0] haddr = 32'd0;
    reg  [1:0]  htrans = 2'b00;
    reg         hwrite = 1'b0;
    reg  [2:0]  hsize = 3'b010;
    reg  [2:0]  hburst = 3'b000;
    reg  [3:0]  hprot = 4'b0011;
    reg  [63:0] hwdata = 64'd0;
    wire [63:0] hrdata;
    wire        hready, hresp;

    wire         br_req_valid, br_req_write, br_rdata_ready, br_wdata_valid;
    wire [31:0]  br_req_addr;
    wire [7:0]   br_req_beats, br_req_tag;
    wire [255:0] br_wdata;
    wire [31:0]  br_wmask;
    wire [4:0]    a_req_ready, a_wdata_ready, a_rdata_valid, a_rdata_last, a_rsp_done, a_busy, a_grant;
    wire [1279:0] a_rdata;
    wire [39:0]   a_rdata_tag, a_rsp_tag, a_credits;
    wire [3:0]    a_err;
    wire [2:0]    mi_cmd;
    wire          mi_cmd_en, mi_cmd_ready, mi_wr_data_rdy, mi_wr_data_en, mi_wr_data_end, mi_rd_data_valid, mi_rd_data_end, mi_burst;
    wire [28:0]   mi_addr;
    wire [255:0]  mi_wr_data, mi_rd_data;
    wire [31:0]   mi_wr_data_mask;

    localparam [15:0] TMO = 16'd300;                // shortened bridge timeout (hclk cycles) for the timeout tests

    eits_p10_ahb64_bridge_rc #(.TIMEOUT(TMO)) u_br (
        .hclk(hclk), .hresetn(hresetn),
        .hsel(hsel), .haddr(haddr), .htrans(htrans), .hwrite(hwrite), .hsize(hsize),
        .hburst(hburst), .hprot(hprot), .hwdata(hwdata),
        .hrdata(hrdata), .hready(hready), .hresp(hresp),
        .rc_en(rc_en), .rd_ahead(rd_ahead),
        .dclk(dclk), .drst_n(drst_n),
        .req_valid(br_req_valid), .req_ready(a_req_ready[4]), .req_write(br_req_write),
        .req_addr(br_req_addr), .req_beats(br_req_beats), .req_tag(br_req_tag),
        .rdata_valid(a_rdata_valid[4]), .rdata_ready(br_rdata_ready), .rdata(a_rdata[4*256 +: 256]),
        .rdata_last(a_rdata_last[4]), .rdata_tag(a_rdata_tag[4*8 +: 8]),
        .rsp_done(a_rsp_done[4]), .rsp_tag(a_rsp_tag[4*8 +: 8]),
        .wdata_valid(br_wdata_valid), .wdata_ready(a_wdata_ready[4]),
        .wdata(br_wdata), .wmask(br_wmask));

    eits_p10_ddr_arb #(.RSP2_AW(5), .RSP4_AW(1), .RQ_AW(6), .WST4_DEPTH(1)) u_arb (
        .clk(dclk), .rst_n(drst_n),
        .req_valid({br_req_valid, 4'b0000}), .req_ready(a_req_ready),
        .req_write({br_req_write, 4'b1010}),
        .req_addr({br_req_addr, 128'd0}), .req_beats({br_req_beats, 32'd0}), .req_tag({br_req_tag, 32'd0}),
        .wdata_valid({br_wdata_valid, 4'b0000}), .wdata_ready(a_wdata_ready),
        .wdata({br_wdata, 1024'd0}), .wmask({br_wmask, 128'd0}),
        .rdata_valid(a_rdata_valid), .rdata_ready({br_rdata_ready, 4'b1111}), .rdata(a_rdata),
        .rdata_last(a_rdata_last), .rdata_tag(a_rdata_tag),
        .rsp_done(a_rsp_done), .rsp_tag(a_rsp_tag),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr), .mi_cmd_ready(mi_cmd_ready),
        .mi_wr_data_rdy(mi_wr_data_rdy), .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
        .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end),
        .mi_burst(mi_burst), .busy(a_busy), .grant(a_grant), .credits(a_credits), .err(a_err));

    ddr3_native_model #(.SEED(32'h5EED_0042), .P_CMD(200), .P_DATA(200), .LAT_MIN(9), .LAT_MAX(21),
                        .REF_PERIOD(780), .REF_LEN(26), .MEM_BEATS(196608)) u_model (
        .clk(dclk), .rst_n(drst_n),
        .cmd(mi_cmd), .cmd_en(mi_cmd_en), .addr(mi_addr), .cmd_ready(mi_cmd_ready),
        .wr_data_rdy(mi_wr_data_rdy), .wr_data(mi_wr_data), .wr_data_en(mi_wr_data_en),
        .wr_data_end(mi_wr_data_end), .wr_data_mask(mi_wr_data_mask),
        .rd_data(mi_rd_data), .rd_data_valid(mi_rd_data_valid), .rd_data_end(mi_rd_data_end));

    // ------------------------------------------------------------------ transfer script (AHB master)
    localparam integer NT = 2048;
    reg [31:0]  t_addr  [0:NT-1];
    reg         t_wr    [0:NT-1];
    reg [2:0]   t_size  [0:NT-1];
    reg [63:0]  t_wd    [0:NT-1];
    reg [1:0]   t_trans [0:NT-1];                   // 2 NONSEQ, 3 SEQ
    reg [3:0]   t_idle  [0:NT-1];                   // IDLE/BUSY cycles before the address phase
    reg         t_ferr  [0:NT-1];                   // the test expects ERROR (timeout / fail-fast)
    reg         t_noeff [0:NT-1];                   // the transfer has no effect on memory (fail-fast, never launched)
    integer     n_t = 0;

    reg         x_legal [0:NT-1];
    reg         x_rerr  [0:NT-1];
    reg [63:0]  x_rd    [0:NT-1];
    reg         x_ovr_v [0:NT-1];                   // expected read data is given by the test (stale-by-design hit)
    reg [63:0]  x_ovr   [0:NT-1];
    reg         x_issued [0:NT-1];
    reg         x_done  [0:NT-1];
    integer     r_acc   [0:NT-1];                   // hcyc at the edge that accepted the address phase
    integer     r_end   [0:NT-1];                   // hcyc at the edge that completed the transfer
    reg         r_err   [0:NT-1];
    integer     n_issued = 0, n_done = 0;

    function automatic is_legal(input [2:0] sz, input [31:0] a);
        begin is_legal = ((sz == 3'b010) && (a[1:0] == 2'b00)) || ((sz == 3'b011) && (a[2:0] == 3'b000)); end
    endfunction
    function automatic [31:0] be_of(input [2:0] sz, input [31:0] a);
        begin be_of = (sz == 3'b011) ? (32'h0000_00FF << {a[4:3], 3'b000}) : (32'h0000_000F << {a[4:2], 2'b00}); end
    endfunction
    function automatic [63:0] lane_rd(input [255:0] beat, input [2:0] sz, input [31:0] a);
        reg [63:0] d64;
        reg [31:0] w32;
        begin
            d64 = beat >> (64 * a[4:3]);
            w32 = beat >> (32 * a[4:2]);
            lane_rd = (sz == 3'b011) ? d64 : (a[2] ? {w32, 32'd0} : {32'd0, w32});
        end
    endfunction

    // write scoreboard queue (program order, filled at the address phase of every legal write that reaches the DDR side)
    reg [25:0]  wq_bi  [0:NT-1];
    reg [255:0] wq_dat [0:NT-1];
    reg [31:0]  wq_be  [0:NT-1];
    integer     wq_n = 0;

    task automatic ref_apply(input [31:0] a, input [2:0] sz, input [63:0] wd);
        integer bi, b;
        reg [255:0] cur, rep;
        reg [31:0] be;
        begin
            bi = a[30:5];
            if (bi >= WB && bi < WB + WSZ) begin
                cur = wref[bi - WB];
                rep = {4{wd}};
                be = be_of(sz, a);
                for (b = 0; b < 32; b = b + 1) if (be[b]) cur[8*b +: 8] = rep[8*b +: 8];
                wref[bi - WB] = cur;
            end else begin
                $display("TB ERROR: write outside the CPU test window %0h", a);
                errors = errors + 1;
            end
        end
    endtask

    // ------------------------------------------------------------------ golden rule monitor state
    reg         golden_en = 1'b1;
    reg         g_ln_v = 1'b0;
    reg [31:0]  g_prev = 32'd0;
    integer     n_hit = 0, n_take = 0, n_miss = 0, n_rdacc = 0, n_wracc = 0;
    integer     n_nat_rd = 0, n_nat_wr = 0;
    integer     last_rd_beat = -1;                  // beat of the last accepted legal read
    integer     rd_hist [0:7];                      // beats of the last eight accepted legal reads (a prefetch may lag behind the CPU)
    integer     rd_hist_wp = 0;
    initial begin : init_hist
        integer q;
        for (q = 0; q < 8; q = q + 1) rd_hist[q] = -1;
    end
    function automatic hist_has(input integer cb);
        integer q;
        begin
            hist_has = 1'b0;
            for (q = 0; q < 8; q = q + 1) if (rd_hist[q] >= 0 && (cb == rd_hist[q] || cb == rd_hist[q] + 1)) hist_has = 1'b1;
        end
    endfunction

    // ------------------------------------------------------------------ AHB master model
    integer a_idx, d_idx, a_ctr;
    reg     a_v, d_v;
    reg     run = 1'b0;
    integer idle_left;
    integer wait_cnt;
    reg     prev_rdy, prev_rsp;
    reg     data_phase_err_seen;
    integer max_wait = 0;
    integer n_err_resp = 0, n_ok_resp = 0;
    reg [31:0] r1;
    reg     noise_en = 1'b1;
    reg     relax_resp = 1'b0;                      // reset tests: a legal transfer may be answered with OKAY or ERROR
    integer cancel_on_err = 0;                      // percent: master cancels the next transfer after the 1st error cycle

    task automatic drive_idle;
        reg [31:0] r;
        begin
            rnd(r);
            hsel   <= noise_en ? r[0] : 1'b0;
            htrans <= (noise_en && r[1]) ? 2'b01 : 2'b00;          // BUSY or IDLE
            haddr  <= noise_en ? {r[31:7], 7'd0} | (r[6:2] << 2) : 32'd0;
            hwrite <= noise_en ? r[8] : 1'b0;
            hsize  <= noise_en ? r[11:9] : 3'b010;
        end
    endtask

    always @(posedge hclk) begin : ahb_master
        reg rdy, rsp, legal, is_rd_hit, g_hit;
        reg [31:0] r;
        if (!hresetn) begin
            // transfers that were on the bus when the system reset hit are dropped
            if (a_v) begin x_done[a_idx] = 1'b1; n_done = n_done + 1; end
            if (d_v) begin x_done[d_idx] = 1'b1; n_done = n_done + 1; end
            a_v = 1'b0; d_v = 1'b0;
            hsel <= 1'b0; htrans <= 2'b00; prev_rdy = 1'b1; prev_rsp = 1'b0; wait_cnt = 0;
            g_ln_v = 1'b0;
        end else begin
            rdy = hready; rsp = hresp;
            // ---------------- slave protocol checks
            if (!d_v) begin
                check(rdy === 1'b1 && rsp === 1'b0, "slave idle: hready must be 1 and hresp 0");
            end else begin
                if (!rdy) begin
                    wait_cnt = wait_cnt + 1;
                    if (wait_cnt > max_wait) max_wait = wait_cnt;
                    if (rsp === 1'b1) data_phase_err_seen = 1'b1;
                    check(wait_cnt < 4 * TMO + 400, "transfer response bounded");
                end
            end
            // ---------------- response of the transfer in data phase
            if (d_v && rdy) begin
                r_end[d_idx] = hcyc; r_err[d_idx] = (rsp === 1'b1);
                if (!x_rerr[d_idx] || (relax_resp && rsp !== 1'b1)) begin
                    if (relax_resp) begin
                        if (rsp === 1'b0 && x_legal[d_idx] && !t_wr[d_idx]) check(hrdata === (x_ovr_v[d_idx] ? x_ovr[d_idx] : x_rd[d_idx]), "read data (lane) matches reference");
                    end else begin
                        check(rsp === 1'b0, "legal transfer answered with OKAY");
                        check(!data_phase_err_seen, "no error cycle inside an OKAY transfer");
                        if (!t_wr[d_idx]) check(hrdata === (x_ovr_v[d_idx] ? x_ovr[d_idx] : x_rd[d_idx]), "read data (lane) matches reference");
                    end
                    n_ok_resp = n_ok_resp + 1;
                end else begin
                    check(rsp === 1'b1, "transfer answered with ERROR (second cycle)");
                    if (!x_rerr[d_idx]) check(relax_resp, "unexpected ERROR for a legal transfer");
                    check(prev_rdy === 1'b0 && prev_rsp === 1'b1, "ERROR is two cycles: first cycle hready=0,hresp=1");
                    n_err_resp = n_err_resp + 1;
                end
                if (rsp === 1'b1 && x_legal[d_idx] && !t_wr[d_idx]) g_ln_v = 1'b0;   // an errored read leaves no valid line
                x_done[d_idx] = 1'b1;
                n_done = n_done + 1;
            end
            prev_rdy = rdy; prev_rsp = rsp;

            // ---------------- advance the pipeline when the slave is ready
            if (rdy) begin
                d_v = a_v; d_idx = a_idx; wait_cnt = 0; data_phase_err_seen = 1'b0;
                if (a_v) begin
                    hwdata <= t_wr[a_idx] ? t_wd[a_idx] : {r1, r1};      // write data in its data phase
                    r_acc[a_idx] = hcyc;
                    legal = x_legal[a_idx];
                    // ---- expectation, in program order (the address phase is accepted now)
                    if (legal) begin
                        if (t_wr[a_idx]) begin
                            if (!t_noeff[a_idx]) begin
                                wq_bi[wq_n]  = t_addr[a_idx][30:5];
                                wq_dat[wq_n] = {4{t_wd[a_idx]}};
                                wq_be[wq_n]  = be_of(t_size[a_idx], t_addr[a_idx]);
                                wq_n = wq_n + 1;
                                ref_apply(t_addr[a_idx], t_size[a_idx], t_wd[a_idx]);
                            end
                            n_wracc = n_wracc + 1;
                        end else begin
                            x_rd[a_idx] = lane_rd(ref_beat(t_addr[a_idx][30:5]), t_size[a_idx], t_addr[a_idx]);
                            n_rdacc = n_rdacc + 1;
                            if (!t_noeff[a_idx]) begin
                                last_rd_beat = t_addr[a_idx][30:5];
                                rd_hist[rd_hist_wp % 8] = t_addr[a_idx][30:5]; rd_hist_wp = rd_hist_wp + 1;
                            end
                        end
                    end
                    // ---- golden rule monitor (rules (a), (b), (d); rule (c) from the DUT age counter)
                    if (golden_en) begin
                        if (legal && !t_wr[a_idx] && !t_noeff[a_idx]) begin
                            g_hit = rc_en && g_ln_v && (t_addr[a_idx] == g_prev + 32'd4) && (t_addr[a_idx][31:5] == g_prev[31:5]) && (u_br.age <= 7'd64);
                            is_rd_hit = u_br.rd_hit;
                            check(is_rd_hit === g_hit, "DUT hit decision equals the golden read-combining rules");
                            if (is_rd_hit) n_hit = n_hit + 1;
                            else if (u_br.pf_match) n_take = n_take + 1;
                            else n_miss = n_miss + 1;
                            g_ln_v = 1'b1; g_prev = t_addr[a_idx];
                        end else begin
                            g_ln_v = 1'b0;                              // write, illegal access or fail-fast transfer
                        end
                    end
                end
                a_v = 1'b0;
                // next address phase
                if (run && a_ctr < n_t) begin
                    if (idle_left > 0) begin
                        idle_left = idle_left - 1;
                        drive_idle;
                    end else begin
                        a_idx = a_ctr; a_v = 1'b1; a_ctr = a_ctr + 1;
                        hsel <= 1'b1; haddr <= t_addr[a_idx]; hwrite <= t_wr[a_idx]; hsize <= t_size[a_idx];
                        htrans <= t_trans[a_idx]; hburst <= 3'b001; hprot <= 4'b0011;
                        x_legal[a_idx] = is_legal(t_size[a_idx], t_addr[a_idx]);
                        x_rerr[a_idx]  = !x_legal[a_idx] || t_ferr[a_idx];
                        x_issued[a_idx] = 1'b1; n_issued = n_issued + 1;
                        if (a_ctr < n_t) idle_left = t_idle[a_ctr]; else idle_left = 0;
                    end
                end else begin
                    drive_idle;
                end
                rnd(r1);
            end else begin
                // wait state: hold the address phase.  After the first ERROR cycle a master may cancel the transfer.
                if (rsp === 1'b1 && a_v && cancel_on_err != 0) begin
                    rnd(r);
                    if ((r[15:8] % 100) < cancel_on_err) begin
                        htrans <= 2'b00; hsel <= 1'b0;
                        x_legal[a_idx] = 1'b0; x_rerr[a_idx] = 1'b0; x_done[a_idx] = 1'b1;    // never reaches the slave
                        n_done = n_done + 1;
                        a_v = 1'b0;
                    end
                end
            end
        end
    end

    task automatic start_script;
        begin a_ctr = 0; idle_left = (n_t > 0) ? t_idle[0] : 0; run = 1'b1; end
    endtask
    task automatic wait_script(input integer max_cycles);
        integer t;
        begin
            t = 0;
            while ((n_done < n_issued || a_ctr < n_t || a_v || d_v) && t < max_cycles) begin @(posedge hclk); t = t + 1; end
            check(t < max_cycles, "AHB script completes within the cycle budget");
            run = 1'b0;
            repeat (4) @(posedge hclk);
        end
    endtask
    task automatic clear_script;
        integer i;
        begin
            n_t = 0; n_issued = 0; n_done = 0; run = 1'b0; a_v = 1'b0; d_v = 1'b0; a_ctr = 0; idle_left = 0;
            for (i = 0; i < NT; i = i + 1) begin
                x_issued[i] = 1'b0; x_legal[i] = 1'b0; x_rerr[i] = 1'b0; x_done[i] = 1'b0; x_ovr_v[i] = 1'b0;
                t_ferr[i] = 1'b0; t_noeff[i] = 1'b0;
            end
        end
    endtask
    task automatic add_t(input [31:0] a, input wr, input [2:0] sz, input [63:0] wd, input [1:0] tr, input [3:0] idl);
        begin
            t_addr[n_t] = a; t_wr[n_t] = wr; t_size[n_t] = sz; t_wd[n_t] = wd; t_trans[n_t] = tr; t_idle[n_t] = idl;
            t_ferr[n_t] = 1'b0; t_noeff[n_t] = 1'b0; x_ovr_v[n_t] = 1'b0;
            n_t = n_t + 1;
        end
    endtask
    task automatic run_script(input integer budget);
        begin start_script; wait_script(budget); end
    endtask
    // word address of beat bi, word w
    function automatic [31:0] wa(input integer bi, input integer w);
        begin wa = (bi << 5) + (w << 2); end
    endfunction

    // ------------------------------------------------------------------ native-bus scoreboard
    integer wc_n = 0, wd_n = 0, wd_pair = 0;
    integer wq_rp = 0;                              // next expected CPU write (program order); dropped on a DDR-side reset
    reg [28:0]  wcq_addr [0:NT-1];
    reg [255:0] wdq_dat  [0:NT-1];
    reg [31:0]  wdq_msk  [0:NT-1];
    reg sb_en = 1'b1;
    always @(posedge dclk) begin : native_sb
        integer b, k;
        reg ok;
        if (drst_n) begin
            if (mi_cmd_en) begin
                check(mi_cmd[2:1] === 2'b00 && mi_addr[2:0] === 3'b000 && mi_burst === 1'b1, "native command well formed");
            end
            check(mi_wr_data_end === mi_wr_data_en, "wr_data_end == wr_data_en");
            if (mi_cmd_en && mi_cmd_ready) begin
                if (mi_cmd == 3'b000) begin
                    wcq_addr[wc_n % NT] = mi_addr; wc_n = wc_n + 1; n_nat_wr = n_nat_wr + 1;
                end else begin
                    n_nat_rd = n_nat_rd + 1;
                    if (sb_en) begin
                        k = mi_addr[28:3];
                        check(hist_has(k), "native read beat = a recently read beat or the next one");
                    end
                end
            end
            if (mi_wr_data_en && mi_wr_data_rdy) begin
                wdq_dat[wd_n % NT] = mi_wr_data; wdq_msk[wd_n % NT] = mi_wr_data_mask; wd_n = wd_n + 1;
            end
            while (wd_pair < wc_n && wd_pair < wd_n) begin
                if (sb_en) begin
                    check(wq_rp < wq_n, "native write corresponds to a legal CPU write");
                    if (wq_rp < wq_n) begin
                        check(wcq_addr[wd_pair % NT][28:3] === wq_bi[wq_rp], "native write beat address");
                        check(wdq_msk[wd_pair % NT] === ~wq_be[wq_rp], "native mask == ~byte enable of the AHB access");
                        ok = 1'b1;
                        for (b = 0; b < 32; b = b + 1)
                            if (wq_be[wq_rp][b] && (wdq_dat[wd_pair % NT][8*b +: 8] !== wq_dat[wq_rp][8*b +: 8])) ok = 1'b0;
                        check(ok, "native write data on the enabled bytes matches hwdata");
                        wq_rp = wq_rp + 1;
                    end
                end
                wd_pair = wd_pair + 1;
            end
        end else begin
            wc_n = 0; wd_n = 0; wd_pair = 0;
            wq_rp = wq_n;                           // writes lost by the DDR-side reset are not expected any more
        end
    end

    // ------------------------------------------------------------------ helpers
    task automatic init_mem;
        integer bi;
        begin
            for (bi = 0; bi < MEMB; bi = bi + 1) u_model.mem[bi] = pat(bi);
            for (bi = 0; bi < WSZ; bi = bi + 1) wref[bi] = pat(WB + bi);
        end
    endtask
    task automatic check_mem(input [8*24-1:0] what);
        integer bi, bad;
        begin
            bad = 0;
            for (bi = WB; bi < WB + WSZ; bi = bi + 1) begin
                if (u_model.mem[bi] !== ref_beat(bi)) begin
                    bad = bad + 1;
                    if (bad <= 3) $display("MEM MISMATCH (%0s) beat=%0h got=%064h exp=%064h", what, bi, u_model.mem[bi], ref_beat(bi));
                end
            end
            checks = checks + 1;
            if (bad != 0) begin errors = errors + 1; $display("FAIL: memory compare (%0s) %0d beats differ", what, bad); end
        end
    endtask
    task automatic check_clean;
        begin
            check(u_model.n_bad_cmd == 0 && u_model.n_oob == 0 && u_model.n_misal == 0 && u_model.n_end_bad == 0 &&
                  u_model.n_wc_over == 0 && u_model.n_wd_over == 0, "native model protocol counters clean");
            check(a_err === 4'd0, "arbiter sticky flags clean");
        end
    endtask
    // engine-style write of a whole beat behind the bridge's back (memory model AND reference)
    task automatic eng_write(input integer bi, input [255:0] d);
        begin u_model.mem[bi] = d; wref[bi - WB] = d; end
    endtask
    task automatic idle_hclk(input integer n);
        begin repeat (n) @(posedge hclk); end
    endtask
    // counters snapshot / delta
    integer s_hit, s_take, s_miss, s_rd, s_wr, s_nrd, s_nwr, s_cyc;
    task automatic snap;
        begin s_hit = n_hit; s_take = n_take; s_miss = n_miss; s_rd = n_rdacc; s_wr = n_wracc; s_nrd = n_nat_rd; s_nwr = n_nat_wr; s_cyc = hcyc; end
    endtask
    // a sequential word-read stream: beat b0, words w0.., count words (NONSEQ first, SEQ afterwards)
    task automatic add_stream(input integer b0, input integer w0, input integer cnt, input [3:0] idl);
        integer i, a;
        begin
            for (i = 0; i < cnt; i = i + 1) begin
                a = (b0 << 5) + ((w0 + i) << 2);
                add_t(a, 1'b0, 3'b010, 64'd0, (i == 0) ? 2'b10 : 2'b11, idl);
            end
        end
    endtask

    // ================================================================== tests
    integer i, j, k, t, kk, ng, nseg;
    reg [31:0] r;
    reg [63:0] w64;
    reg [255:0] nb, ob;
    integer cyc_nopf, cyc_pf, n_pass;
    integer base_b, ra;
    reg [3:0] id4;

    initial begin
        if ($value$plusargs("SEEDX=%d", seed_x)) rng = rng ^ seed_x;
        clear_script;
        for (i = 0; i < NT; i = i + 1) begin r_acc[i] = 0; r_end[i] = 0; r_err[i] = 1'b0; x_rd[i] = 64'd0; x_ovr[i] = 64'd0; end
        a_idx = 0; d_idx = 0; r1 = 32'd0; prev_rdy = 1'b1; prev_rsp = 1'b0; wait_cnt = 0; data_phase_err_seen = 1'b0;
        init_mem;
        // ---------------- reset
        hresetn = 1'b0; drst_n = 1'b0;
        repeat (6) @(posedge hclk);
        hresetn = 1'b1;
        repeat (3) @(posedge hclk);
        drst_n = 1'b1;
        repeat (80) @(posedge hclk);                 // QUIET and the reset stretch of the bridge have passed

        // ================================================================ G1: rc_en = 0, random transfers (plain bridge behaviour)
        rc_en = 1'b0; rd_ahead = 1'b0;
        clear_script;
        for (i = 0; i < 300; i = i + 1) begin
            rnd(r);
            ra = WB + (r[19:10] % 64);                      // beats WB .. WB+63
            kk = r[3:0];
            if (kk < 5) add_t(wa(ra, r[6:4]), 1'b0, 3'b010, 64'd0, 2'b10 | r[7], r[9:8]);                     // word read
            else if (kk < 7) add_t(wa(ra, {r[6:5], 1'b0}), 1'b0, 3'b011, 64'd0, 2'b10 | r[7], r[9:8]);       // dword read
            else if (kk < 11) begin rnd(r); add_t(wa(ra, r[6:4]), 1'b1, 3'b010, {r, ~r}, 2'b10, 4'd0); end   // word write
            else if (kk < 13) begin rnd(r); add_t(wa(ra, {r[6:5], 1'b0}), 1'b1, 3'b011, {r, ~r}, 2'b11, 4'd1); end
            else if (kk < 14) add_t(wa(ra, r[6:4]) + 32'd2, 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);              // misaligned word
            else if (kk < 15) add_t(wa(ra, r[6:4]), 1'b0, 3'b000, 64'd0, 2'b10, 4'd0);                      // byte
            else add_t(wa(ra, r[6:4]), 1'b1, 3'b001, 64'd0, 2'b11, 4'd0);                                    // halfword
        end
        snap;
        run_script(300 * 1200);
        check(n_hit - s_hit == 0, "G1: rc_en=0 produces no hit");
        check(n_nat_rd - s_nrd == (n_rdacc - s_rd), "G1: rc_en=0: one native read per legal read");
        check_mem("G1");
        check_clean;
        $display("G1 done: reads=%0d writes=%0d hits=%0d errors-resp=%0d hcyc=%0d", n_rdacc - s_rd, n_wracc - s_wr, n_hit - s_hit, n_err_resp, hcyc);

        // ================================================================ G2: read-combining rules (rc_en = 1, rd_ahead = 0)
        rc_en = 1'b1; rd_ahead = 1'b0;
        // ---- G2a: eight sequential words of one beat: one native read, seven hits two hclk apart
        clear_script; add_stream(WB + 100, 0, 8, 4'd0);
        snap; run_script(20000);
        check(n_nat_rd - s_nrd == 1, "G2a: eight sequential words cost one native read");
        check(n_hit - s_hit == 7 && n_miss - s_miss == 1, "G2a: 1 miss + 7 hits");
        for (i = 1; i < 8; i = i + 1) check(r_end[i] - r_end[i-1] == 2, "G2a: a hit completes 2 hclk after the previous transfer");
        // ---- G2b: 24 sequential words cross three beats (no prefetch): three native reads, 21 hits
        clear_script; add_stream(WB + 110, 0, 24, 4'd0);
        snap; run_script(30000);
        check(n_nat_rd - s_nrd == 3, "G2b: three beats cost three native reads");
        check(n_hit - s_hit == 21 && n_miss - s_miss == 3, "G2b: 3 misses + 21 hits");
        // ---- G2c: polling the same word: every read is a native read and sees the new value at once
        clear_script;
        for (i = 0; i < 12; i = i + 1) add_t(wa(WB + 120, 3), 1'b0, 3'b010, 64'd0, 2'b10, 4'd2);
        snap;
        start_script;
        for (i = 0; i < 12; i = i + 1) begin
            while (a_ctr <= i) @(posedge hclk);              // transfer i is on the bus
            nb = pat(32'h1000 + i);                          // an "engine" changes the beat while the CPU polls it
            while (!x_done[i]) @(posedge hclk);
            eng_write(WB + 120, nb);
        end
        wait_script(20000);
        check(n_hit - s_hit == 0, "G2c: polling one word never hits");
        check(n_nat_rd - s_nrd == 12, "G2c: 12 polls = 12 native reads");
        // ---- G2d: non-sequential reads inside one beat (skip, backward, repeat) are all misses
        clear_script;
        add_t(wa(WB + 130, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        add_t(wa(WB + 130, 2), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        add_t(wa(WB + 130, 1), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        add_t(wa(WB + 130, 1), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        add_t(wa(WB + 130, 7), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        add_t(wa(WB + 130, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        snap; run_script(20000);
        check(n_hit - s_hit == 0 && n_nat_rd - s_nrd == 6, "G2d: skips, backward steps and repeats all miss");
        // ---- G2e: age (black-box): hit after 30 idle hclk, miss after 100
        clear_script; add_t(wa(WB + 140, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0); run_script(5000);
        idle_hclk(30);
        clear_script; add_t(wa(WB + 140, 1), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        snap; run_script(5000);
        check(n_hit - s_hit == 1, "G2e: a sequential read 30 hclk after the fill hits");
        idle_hclk(100);
        clear_script; add_t(wa(WB + 140, 2), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        snap; run_script(5000);
        check(n_hit - s_hit == 0 && n_nat_rd - s_nrd == 1, "G2e: a sequential read 100 hclk after the fill misses (age rule)");
        // ---- G2f: rule (c) boundary with the age counter forced: 63 and 64 hit, 65 misses
        for (kk = 63; kk <= 65; kk = kk + 1) begin
            clear_script; add_t(wa(WB + 150, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0); run_script(5000);
            force u_br.age = kk[6:0];
            clear_script; add_t(wa(WB + 150, 1), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
            snap; run_script(5000);
            release u_br.age;
            if (kk <= 64) check(n_hit - s_hit == 1, "G2f: age <= 64 hits");
            else          check(n_hit - s_hit == 0 && n_nat_rd - s_nrd == 1, "G2f: age 65 misses");
        end
        // ---- G2g: a write invalidates (same beat): read w0, write w1, read w2 -> miss with the new data
        clear_script;
        add_t(wa(WB + 160, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        add_t(wa(WB + 160, 1), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);
        rnd(r); add_t(wa(WB + 160, 4), 1'b1, 3'b010, {r, r}, 2'b10, 4'd0);
        add_t(wa(WB + 160, 2), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);                       // not sequential after the write anyway
        add_t(wa(WB + 160, 3), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);                       // sequential after a fresh fill: hit
        add_t(wa(WB + 160, 4), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);                       // hit on the line filled after the write: reads back the written word
        snap; run_script(20000);
        check(n_hit - s_hit == 3 && n_miss - s_miss == 2, "G2g: write invalidates: miss after it, hits resume on the new line");
        // write to a different beat also invalidates
        clear_script;
        add_t(wa(WB + 161, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        rnd(r); add_t(wa(WB + 170, 0), 1'b1, 3'b010, {r, r}, 2'b10, 4'd0);
        add_t(wa(WB + 161, 1), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        snap; run_script(20000);
        check(n_hit - s_hit == 0, "G2g: a write to another beat invalidates as well");
        // ---- G2h: engine write to a cached beat followed by CPU reads
        clear_script;
        add_t(wa(WB + 180, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        add_t(wa(WB + 180, 1), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);
        run_script(5000);
        ob = ref_beat(WB + 180);
        nb = pat(32'h2000); eng_write(WB + 180, nb);
        clear_script;
        add_t(wa(WB + 180, 2), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);                       // sequential, inside the age: served from the old line
        x_ovr_v[0] = 1'b1; x_ovr[0] = lane_rd(ob, 3'b010, wa(WB + 180, 2));
        add_t(wa(WB + 180, 2), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);                       // the same word again: a miss, sees the engine's data
        add_t(wa(WB + 180, 3), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);                       // hit on the NEW line
        snap; run_script(10000);
        check(n_hit - s_hit == 2 && n_miss - s_miss == 1, "G2h: old-line hit inside the age, then miss and new-line hit");
        eng_write(WB + 180, pat(32'h2001));
        idle_hclk(90);
        clear_script;
        add_t(wa(WB + 180, 4), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);                       // sequential but older than 64 hclk: fresh data
        snap; run_script(5000);
        check(n_hit - s_hit == 0 && n_nat_rd - s_nrd == 1, "G2h: after the age limit the engine write is visible");
        // ---- G2i: wrapped ring address: sequential to the end of a 2-beat ring, jump back to its start
        clear_script;
        add_stream(WB + 190, 0, 16, 4'd0);                                               // two beats
        add_t(wa(WB + 190, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);                       // wrap: not sequential
        add_t(wa(WB + 190, 1), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);                       // sequential again: hit
        snap; run_script(20000);
        check(n_nat_rd - s_nrd == 3 && n_hit - s_hit == 14 + 1, "G2i: the wrap misses and a fresh sequence starts");
        // ---- G2j: dword reads: sequential dwords hit; word then dword mix
        clear_script;
        add_t(wa(WB + 200, 0), 1'b0, 3'b011, 64'd0, 2'b10, 4'd0);                       // dword 0 (words 0,1)
        add_t(wa(WB + 200, 1), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);                       // word 1 = prev + 4: hit
        add_t(wa(WB + 200, 2), 1'b0, 3'b011, 64'd0, 2'b11, 4'd0);                       // dword at words 2,3 = prev + 4: hit
        add_t(wa(WB + 200, 3), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);                       // hit
        add_t(wa(WB + 200, 4), 1'b0, 3'b011, 64'd0, 2'b11, 4'd0);                       // hit
        add_t(wa(WB + 200, 6), 1'b0, 3'b011, 64'd0, 2'b11, 4'd0);                       // prev + 8: not sequential, miss
        snap; run_script(20000);
        check(n_hit - s_hit == 4 && n_miss - s_miss == 2, "G2j: sequential word/dword mix hits, prev+8 misses");
        // ---- G2k: an illegal access between two sequential reads breaks the sequence
        clear_script;
        add_t(wa(WB + 210, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        add_t(wa(WB + 210, 1), 1'b0, 3'b000, 64'd0, 2'b10, 4'd0);                       // byte read: ERROR
        add_t(wa(WB + 210, 1), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        snap; run_script(10000);
        check(n_hit - s_hit == 0, "G2k: an ERROR access clears the sequence");
        // ---- G2l: rc_en toggled off in the middle: no hit while off, hits again when on
        clear_script; add_stream(WB + 220, 0, 4, 4'd0); run_script(10000);
        rc_en = 1'b0;
        clear_script; add_stream(WB + 220, 4, 4, 4'd0);
        snap; run_script(10000);
        check(n_hit - s_hit == 0, "G2l: rc_en=0: no hit");
        rc_en = 1'b1;
        clear_script; add_stream(WB + 221, 0, 4, 4'd0);
        snap; run_script(10000);
        check(n_hit - s_hit == 3, "G2l: rc_en=1 again: hits");
        check_mem("G2"); check_clean;

        // ================================================================ G3: next-beat prefetch (rd_ahead = 1)
        // ---- G3a: 64 sequential words: data exact, fewer cycles than without prefetch
        rd_ahead = 1'b0; idle_hclk(10);
        clear_script; add_stream(WB + 300, 0, 64, 4'd0);
        snap; run_script(40000);
        cyc_nopf = hcyc - s_cyc;
        check(n_nat_rd - s_nrd == 8, "G3a: no prefetch: 8 beats = 8 native reads");
        rd_ahead = 1'b1; idle_hclk(10);
        clear_script; add_stream(WB + 310, 0, 64, 4'd0);
        snap; run_script(40000);
        cyc_pf = hcyc - s_cyc;
        check(n_nat_rd - s_nrd >= 8 && n_nat_rd - s_nrd <= 9, "G3a: prefetch: 8 or 9 native reads (the last prefetch may be pending)");
        check(n_take - s_take >= 4, "G3a: most beat boundaries are taken from the prefetch");
        check(cyc_pf * 10 < cyc_nopf * 9, "G3a: prefetch is at least 10% faster than plain read combining");
        $display("G3a: 64-word stream hcyc: no prefetch %0d, prefetch %0d (takes %0d, hits %0d)", cyc_nopf, cyc_pf, n_take - s_take, n_hit - s_hit);
        // ---- G3b: a write while a prefetched beat is held discards it (no stale beat, no flags)
        clear_script; add_stream(WB + 320, 0, 3, 4'd0); run_script(10000);
        idle_hclk(40);                                       // the prefetch of the next beat has arrived and is held
        rnd(r);
        clear_script;
        add_t(wa(WB + 330, 5), 1'b1, 3'b010, {r, r}, 2'b10, 4'd0);
        add_t(wa(WB + 321, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);                       // a read of the held beat after a write: fresh read
        add_t(wa(WB + 321, 1), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);
        snap; run_script(20000);
        check(n_take - s_take == 0, "G3b: nothing is taken from a discarded prefetch");
        check_clean;
        // ---- G3c: a jump while the prefetch is in flight
        clear_script; add_stream(WB + 340, 0, 4, 4'd0);
        add_t(wa(WB + 350, 2), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        add_t(wa(WB + 350, 3), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);
        snap; run_script(20000);
        check_clean;
        // ---- G3d: a held prefetch older than the age limit is refetched (the engine changed the beat meanwhile)
        clear_script; add_stream(WB + 360, 0, 8, 4'd0); run_script(10000);       // words 0..7 of the beat, prefetch of beat 361 launched
        idle_hclk(120);
        eng_write(WB + 361, pat(32'h3001));
        clear_script; add_t(wa(WB + 361, 0), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);   // sequential word 0 of the next beat: too old, refetch
        snap; run_script(10000);
        check(n_hit - s_hit == 0 && n_nat_rd - s_nrd == 1, "G3d: an aged prefetch is not served: one refetch");
        check_mem("G3"); check_clean;
        // ---- G3e: prefetch + rc_en off: nothing is prefetched
        rc_en = 1'b0; idle_hclk(10);
        clear_script; add_stream(WB + 370, 0, 24, 4'd0);
        snap; run_script(20000);
        check(n_nat_rd - s_nrd == 24 && n_hit - s_hit == 0, "G3e: rc_en=0 disables hits and prefetch");
        rc_en = 1'b1;

        // ================================================================ G4: timeout, fail-fast, DDR-side and AHB-side resets
        rd_ahead = 1'b0;
        // ---- G4a: DDR stalled: a read times out with ERROR, later transfers fail fast, everything recovers
        clear_script;
        add_t(wa(WB + 400, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);                       // victim
        t_ferr[0] = 1'b1;
        add_t(wa(WB + 401, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);                       // fails fast while the late response is outstanding
        t_ferr[1] = 1'b1; t_noeff[1] = 1'b1;
        add_t(wa(WB + 402, 0), 1'b1, 3'b010, 64'd5, 2'b10, 4'd0);
        t_ferr[2] = 1'b1; t_noeff[2] = 1'b1;
        golden_en = 1'b0;
        u_model.stall_all = 1'b1;
        start_script;
        t = 0; while (!x_done[0] && t < 6 * TMO) begin @(posedge hclk); t = t + 1; end
        check(x_done[0] && t > TMO - 40 && t < 3 * TMO, "G4a: the victim is answered with ERROR after about TIMEOUT hclk");
        while (!x_done[2] && t < 12 * TMO) begin @(posedge hclk); t = t + 1; end
        check(x_done[1] && x_done[2], "G4a: fail-fast transfers complete while the DDR is stalled");
        u_model.stall_all = 1'b0;
        wait_script(20000);
        idle_hclk(120);
        golden_en = 1'b1; g_ln_v = 1'b0;
        clear_script;
        add_t(wa(WB + 403, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        add_t(wa(WB + 403, 1), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);
        add_t(wa(WB + 400, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        run_script(20000);
        check(r_err[0] == 1'b0 && r_err[1] == 1'b0 && r_err[2] == 1'b0, "G4a: after the late response is gone, transfers are OKAY again");
        check_clean;
        // ---- G4b: a write that times out is still performed once by the DDR side
        clear_script;
        rnd(r); add_t(wa(WB + 410, 6), 1'b1, 3'b010, {r, r}, 2'b10, 4'd0);
        t_ferr[0] = 1'b1;
        golden_en = 1'b0;
        u_model.stall_all = 1'b1;
        start_script;
        t = 0; while (!x_done[0] && t < 6 * TMO) begin @(posedge hclk); t = t + 1; end
        u_model.stall_all = 1'b0;
        wait_script(20000);
        idle_hclk(200);
        golden_en = 1'b1; g_ln_v = 1'b0;
        clear_script; add_t(wa(WB + 410, 6), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0); run_script(5000);
        check_mem("G4b"); check_clean;
        // ---- G4c: DDR-side reset (drst_n low) inside the age window: the line must be gone, the next sequential read is a fresh miss
        clear_script; add_stream(WB + 420, 0, 3, 4'd0); run_script(10000);              // line = beat 420, words 0..2 read
        drst_n = 1'b0; g_ln_v = 1'b0;                                                    // golden: a DDR-side reset clears the line
        idle_hclk(3);
        eng_write(WB + 420, pat(32'h4001));                                              // content changes behind the reset
        drst_n = 1'b1;
        idle_hclk(24);                                                                   // well inside the 64 hclk age window
        relax_resp = 1'b1;                                                               // the bridge may still answer ERROR while the link is coming back
        clear_script;
        add_t(wa(WB + 420, 3), 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);                       // sequential after the old stream: must NOT hit the stale line
        snap; run_script(10000);
        relax_resp = 1'b0;
        check(n_hit - s_hit == 0, "G4c: no hit on the old line after a DDR-side reset");
        idle_hclk(150);
        clear_script; add_stream(WB + 420, 3, 4, 4'd0);
        run_script(10000);
        check(r_err[0] == 1'b0 && r_err[3] == 1'b0, "G4c: transfers are OKAY again after the DDR-side reset");
        check_clean;
        // ---- G4c2: DDR-side reset with a read in flight: ERROR or OKAY with correct data, then normal operation
        relax_resp = 1'b1; golden_en = 1'b0;
        clear_script;
        add_t(wa(WB + 421, 0), 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);                       // miss in flight when the DDR side resets
        start_script;
        idle_hclk(6);
        drst_n = 1'b0; idle_hclk(12);
        drst_n = 1'b1;
        wait_script(20000);
        idle_hclk(150);
        relax_resp = 1'b0; golden_en = 1'b1; g_ln_v = 1'b0;
        clear_script; add_stream(WB + 421, 0, 10, 4'd0);
        run_script(20000);
        check(r_err[0] == 1'b0, "G4c2: OKAY after the DDR-side reset");
        check_clean;
        // ---- G4d: AHB-side reset with a prefetch held and a transfer in flight
        rd_ahead = 1'b1;
        clear_script; add_stream(WB + 430, 0, 4, 4'd0); run_script(10000);
        idle_hclk(40);
        relax_resp = 1'b1; golden_en = 1'b0;
        clear_script; add_stream(WB + 430, 4, 8, 4'd0);
        start_script;
        idle_hclk(14);
        hresetn = 1'b0; idle_hclk(4); hresetn = 1'b1;
        wait_script(20000);
        idle_hclk(150);
        relax_resp = 1'b0; golden_en = 1'b1; g_ln_v = 1'b0;
        clear_script; add_stream(WB + 431, 0, 10, 4'd0);
        snap; run_script(20000);
        check(r_err[0] == 1'b0, "G4d: transfers are OKAY after the AHB-side reset");
        rd_ahead = 1'b0;
        check_mem("G4"); check_clean;

        // ================================================================ G5: random soak (rc_en / rd_ahead toggled between segments)
        nseg = 8;
        for (ng = 0; ng < nseg; ng = ng + 1) begin
            rnd(r);
            rc_en = (ng % 4 != 3); rd_ahead = r[0] & rc_en;
            idle_hclk(8);
            clear_script;
            base_b = WB + 500 + (ng % 4) * 8;
            for (i = 0; i < 160; i = i + 1) begin
                rnd(r);
                ra = base_b + (r[18:16] % 6);                   // six beats of the segment
                kk = r[3:0];
                id4 = (r[13:10] == 4'd0) ? r[9:8] : 4'd0;
                if (kk < 9) begin                               // sequential continuation of the previous read (most of the time)
                    if (n_t > 0 && !t_wr[n_t-1] && t_size[n_t-1] == 3'b010 && t_addr[n_t-1][31:5] >= base_b && t_addr[n_t-1][31:5] < base_b + 6)
                        add_t(t_addr[n_t-1] + 32'd4, 1'b0, 3'b010, 64'd0, 2'b11, id4);
                    else add_t(wa(ra, r[6:4]), 1'b0, 3'b010, 64'd0, 2'b10, id4);
                end else if (kk < 11) add_t(wa(ra, r[6:4]), 1'b0, 3'b010, 64'd0, 2'b10, id4);                        // random word read
                else if (kk < 12) add_t(wa(ra, {r[6:5], 1'b0}), 1'b0, 3'b011, 64'd0, 2'b10, id4);                 // dword read
                else if (kk < 14) begin rnd(r); add_t(wa(ra, r[6:4]), 1'b1, 3'b010, {r, ~r}, 2'b10, 4'd0); end    // word write
                else if (kk < 15) begin rnd(r); add_t(wa(ra, {r[6:5], 1'b0}), 1'b1, 3'b011, {r, ~r}, 2'b11, 4'd0); end
                else add_t(wa(ra, r[6:4]), 1'b0, 3'b001, 64'd0, 2'b10, 4'd0);                                       // halfword: ERROR
                // keep the stream walking: a sequential read past the end of the six beats restarts the segment
                if (!t_wr[n_t-1] && t_addr[n_t-1][31:5] >= base_b + 6) t_addr[n_t-1] = wa(base_b, 0);
            end
            snap;
            run_script(160 * 1500);
            $display("G5 segment %0d: rc_en=%0d rd_ahead=%0d reads=%0d hits=%0d takes=%0d native reads=%0d hcyc=%0d", ng, rc_en, rd_ahead, n_rdacc - s_rd, n_hit - s_hit, n_take - s_take, n_nat_rd - s_nrd, hcyc - s_cyc);
        end
        rc_en = 1'b1; rd_ahead = 1'b0;
        idle_hclk(200);
        check_mem("G5"); check_clean;
        check(n_hit > 100, "soak exercised read-combining hits");

        // ---------------- verdict
        repeat (40) @(posedge hclk);
        $display("stats: reads=%0d writes=%0d hits=%0d takes=%0d misses=%0d native reads=%0d native writes=%0d err-resp=%0d max_wait=%0d",
                 n_rdacc, n_wracc, n_hit, n_take, n_miss, n_nat_rd, n_nat_wr, n_err_resp, max_wait);
        if (errors == 0) begin
            $display("TB_P10_AHBRC: PASS checks=%0d errors=0", checks);
            $finish;
        end else begin
            $display("TB_P10_AHBRC: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_AHBRC FAIL");
        end
    end
    initial begin #400_000_000; $display("TB_P10_AHBRC: FAIL watchdog"); $fatal(1, "TB_P10_AHBRC watchdog"); end
endmodule
