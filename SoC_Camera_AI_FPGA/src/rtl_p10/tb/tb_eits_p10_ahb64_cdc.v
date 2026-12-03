`timescale 1ns/1ps
// tb_eits_p10_ahb64_cdc - self-checking TB of eits_p10_ahb64_bridge with its
// ddr_hclk -> dma_clk crossing (P8-03c, T-02).
//
// Chain under test: pipelined AHB-Lite master model (hclk) -> eits_p10_ahb64_bridge
// -> eits_p10_ddr_arb (client 4) -> Verification/soc_sim/models/ddr3_native_model.v
// (dclk).  The two clocks are unrelated: periods and the hclk phase come from
// plusargs (+HP=<ns> +DP=<ns> +PH=<ns>), the runner sweeps 50/100 MHz with several
// phases, a skewed variant and non-integer ratios.
//
// Independent references: pat()-based memory image + per-transfer expectations
// computed here (AHB byte lanes, 32-bit read lane = hrdata[63:32] when haddr[2],
// native byte mask = ~byte-enable); the native bus is checked command by command
// against the issued legal AHB transfers (no replay, no loss, right data/mask).
//
// The master model follows AHB-Lite: the next address phase overlaps the data
// phase, wait states hold the address, IDLE/BUSY cycles are inserted randomly,
// ERROR is a two-cycle response.  Slave checks: hready/hresp idle values, error
// pattern, bounded wait states.
module tb_eits_p10_ahb64_cdc;
    // ------------------------------------------------------------------ clocks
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

    reg [31:0] rng = 32'h1F2E3D4C;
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
        begin for (w = 0; w < 8; w = w + 1) r[32*w +: 32] = h32(bi * 8 + w + 32'h1357_9BDF); pat = r; end
    endfunction

    localparam integer MEMB = 196608;               // model window in beats
    localparam integer WB   = 32'h10000;            // CPU test window: beats [WB, WB + WSZ)
    localparam integer WSZ  = 4096;
    reg [255:0] wref [0:WSZ-1];
    function automatic [255:0] ref_beat(input integer bi);
        begin ref_beat = (bi >= WB && bi < WB + WSZ) ? wref[bi - WB] : pat(bi); end
    endfunction

    // ------------------------------------------------------------------ DUT chain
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

    localparam [15:0] TMO = 16'd300;                // shortened bridge timeout (hclk cycles) for the timeout test

    eits_p10_ahb64_bridge #(.TIMEOUT(TMO)) u_br (
        .hclk(hclk), .hresetn(hresetn),
        .hsel(hsel), .haddr(haddr), .htrans(htrans), .hwrite(hwrite), .hsize(hsize),
        .hburst(hburst), .hprot(hprot), .hwdata(hwdata),
        .hrdata(hrdata), .hready(hready), .hresp(hresp),
        .dclk(dclk), .drst_n(drst_n),
        .req_valid(br_req_valid), .req_ready(a_req_ready[4]), .req_write(br_req_write),
        .req_addr(br_req_addr), .req_beats(br_req_beats), .req_tag(br_req_tag),
        .rdata_valid(a_rdata_valid[4]), .rdata_ready(br_rdata_ready), .rdata(a_rdata[4*256 +: 256]),
        .rdata_last(a_rdata_last[4]), .rdata_tag(a_rdata_tag[4*8 +: 8]),
        .rsp_done(a_rsp_done[4]), .rsp_tag(a_rsp_tag[4*8 +: 8]),
        .wdata_valid(br_wdata_valid), .wdata_ready(a_wdata_ready[4]),
        .wdata(br_wdata), .wmask(br_wmask));

    eits_p10_ddr_arb #(.RSP4_AW(1)) u_arb (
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
    localparam integer NT = 4096;
    reg [31:0] t_addr [0:NT-1];
    reg        t_wr   [0:NT-1];
    reg [2:0]  t_size [0:NT-1];
    reg [63:0] t_wd   [0:NT-1];
    reg [1:0]  t_trans [0:NT-1];                    // 2 NONSEQ, 3 SEQ
    reg [3:0]  t_idle [0:NT-1];                     // IDLE/BUSY cycles before the address phase
    reg        t_ferr [0:NT-1];                     // test forces an ERROR expectation (timeout / fail-fast)
    integer    n_t = 0;

    // per-transfer expectation, filled when the address phase is presented (program order)
    reg        x_legal [0:NT-1];
    reg        x_rerr  [0:NT-1];                    // expected response is ERROR
    reg [63:0] x_rd    [0:NT-1];                    // expected hrdata (read)
    reg [255:0] x_wdat [0:NT-1];                    // expected native write data (replicated lanes)
    reg [31:0] x_be    [0:NT-1];                    // expected byte enable
    reg [25:0] x_bi    [0:NT-1];                    // beat index
    reg        x_issued [0:NT-1];
    reg        x_done  [0:NT-1];
    reg        x_matched [0:NT-1];                  // native command matched (scoreboard)
    integer    n_issued = 0, n_done = 0;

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

    // reference update for a legal write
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

    // ------------------------------------------------------------------ AHB master model
    integer a_idx, d_idx, a_ctr;                    // transfer in address phase / data phase
    reg     a_v, d_v;                               // valid flags
    reg     run = 1'b0;
    integer idle_left;
    integer m_state;                                // 0 idle, 1 running
    integer wait_cnt;                               // wait states of the current data phase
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
        reg rdy, rsp;
        reg [31:0] r;
        integer j;
        if (!hresetn) begin
            // transfers that were on the bus when the system reset hit are dropped
            if (a_v) begin x_done[a_idx] = 1'b1; n_done = n_done + 1; end
            if (d_v) begin x_done[d_idx] = 1'b1; n_done = n_done + 1; end
            a_v = 1'b0; d_v = 1'b0; m_state = 0;
            hsel <= 1'b0; htrans <= 2'b00; prev_rdy = 1'b1; prev_rsp = 1'b0; wait_cnt = 0;
        end else begin
            rdy = hready; rsp = hresp;
            // ---------------- slave protocol checks
            if (!d_v) begin
                check(rdy === 1'b1 && rsp === 1'b0, "slave idle: hready must be 1 and hresp 0");
            end else begin
                if (!rdy) begin
                    wait_cnt = wait_cnt + 1;
                    if (wait_cnt > max_wait) max_wait = wait_cnt;
                    if (rsp === 1'b1) begin
                        data_phase_err_seen = 1'b1;
                    end
                    check(wait_cnt < 2000, "transfer response bounded");
                end
            end
            // ---------------- response of the transfer in data phase
            if (d_v && rdy) begin
                if (!x_rerr[d_idx] || (relax_resp && rsp !== 1'b1)) begin
                    if (relax_resp) begin
                        // OKAY is acceptable; if so, the data must be right
                        if (rsp === 1'b0 && x_legal[d_idx] && !t_wr[d_idx]) check(hrdata === x_rd[d_idx], "read data (lane) matches reference");
                    end else begin
                        check(rsp === 1'b0, "legal transfer answered with OKAY");
                        check(!data_phase_err_seen, "no error cycle inside an OKAY transfer");
                        if (!t_wr[d_idx]) check(hrdata === x_rd[d_idx], "read data (lane) matches reference");
                    end
                    n_ok_resp = n_ok_resp + 1;
                end else begin
                    check(rsp === 1'b1, "transfer answered with ERROR (second cycle)");
                    if (!x_rerr[d_idx]) check(relax_resp, "unexpected ERROR for a legal transfer");
                    check(prev_rdy === 1'b0 && prev_rsp === 1'b1, "ERROR is two cycles: first cycle hready=0,hresp=1");
                    n_err_resp = n_err_resp + 1;
                end
                x_done[d_idx] = 1'b1;
                n_done = n_done + 1;
            end
            prev_rdy = rdy; prev_rsp = rsp;

            // ---------------- advance the pipeline when the slave is ready
            if (rdy) begin
                d_v = a_v; d_idx = a_idx; wait_cnt = 0; data_phase_err_seen = 1'b0;
                if (a_v) begin
                    hwdata <= t_wr[a_idx] ? t_wd[a_idx] : {r1, r1};      // write data in its data phase
                    // expectation, in program order (the address phase is accepted now)
                    if (x_legal[a_idx]) begin
                        if (t_wr[a_idx]) begin
                            x_wdat[a_idx] = {4{t_wd[a_idx]}};
                            x_be[a_idx] = be_of(t_size[a_idx], t_addr[a_idx]);
                            ref_apply(t_addr[a_idx], t_size[a_idx], t_wd[a_idx]);
                        end else begin
                            x_rd[a_idx] = lane_rd(ref_beat(t_addr[a_idx][30:5]), t_size[a_idx], t_addr[a_idx]);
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
                        x_bi[a_idx] = t_addr[a_idx][30:5];
                        if (a_ctr < n_t) idle_left = t_idle[a_ctr]; else idle_left = 0;
                    end
                end else begin
                    drive_idle;
                end
                rnd(r1);
            end else begin
                // wait state: hold the address phase.  After the first ERROR cycle a master may cancel
                // the transfer in its address phase.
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

    task automatic start_script;     // begin presenting transfers from index 0
        begin
            a_ctr = 0; idle_left = (n_t > 0) ? t_idle[0] : 0; run = 1'b1;
        end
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

    // ------------------------------------------------------------------ native-bus scoreboard
    // accepted commands are matched, in order, against the issued legal transfers that were not yet matched
    integer sb_scan = 0;
    integer n_nat_rd = 0, n_nat_wr = 0, n_dat_acc = 0;
    integer wc_idx [0:NT-1];                        // transfer index of the k-th write command
    integer wc_n = 0, wd_pair = 0;
    reg [255:0] wdat_q [0:NT-1];
    reg [31:0]  wmsk_q [0:NT-1];
    integer wd_n = 0;
    reg sb_en = 1'b1;
    always @(posedge dclk) begin : native_sb
        integer j, found;
        reg [25:0] bi;
        reg ok;
        integer b;
        if (drst_n) begin
            if (mi_cmd_en) begin
                check(mi_cmd[2:1] === 2'b00 && mi_addr[2:0] === 3'b000 && mi_burst === 1'b1, "native command well formed");
            end
            check(mi_wr_data_end === mi_wr_data_en, "wr_data_end == wr_data_en");
            if (mi_cmd_en && mi_cmd_ready) begin
                bi = mi_addr[28:3];
                found = -1;
                for (j = sb_scan; j < a_ctr && found < 0; j = j + 1) begin
                    if (x_issued[j] && x_legal[j] && !x_matched[j] &&
                        (t_wr[j] == (mi_cmd == 3'b000)) && x_bi[j] == bi) found = j;
                end
                if (sb_en) begin
                    check(found >= 0, "native command corresponds to an issued, not yet executed AHB transfer");
                end
                if (found >= 0) begin
                    x_matched[found] = 1'b1;
                    while (sb_scan < a_ctr && (x_matched[sb_scan] || !x_legal[sb_scan] || !x_issued[sb_scan])) sb_scan = sb_scan + 1;
                end
                if (mi_cmd == 3'b000) begin wc_idx[wc_n % NT] = found; wc_n = wc_n + 1; n_nat_wr = n_nat_wr + 1; end
                else n_nat_rd = n_nat_rd + 1;
            end
            if (mi_wr_data_en && mi_wr_data_rdy) begin
                wdat_q[wd_n % NT] = mi_wr_data; wmsk_q[wd_n % NT] = mi_wr_data_mask; wd_n = wd_n + 1; n_dat_acc = n_dat_acc + 1;
            end
            while (wd_pair < wc_n && wd_pair < wd_n) begin
                j = wc_idx[wd_pair % NT];
                if (j >= 0 && sb_en) begin
                    check(wmsk_q[wd_pair % NT] === ~x_be[j], "native mask == ~byte enable of the AHB access");
                    ok = 1'b1;
                    for (b = 0; b < 32; b = b + 1)
                        if (x_be[j][b] && (wdat_q[wd_pair % NT][8*b +: 8] !== x_wdat[j][8*b +: 8])) ok = 1'b0;
                    check(ok, "native write data on the enabled bytes matches hwdata");
                end
                wd_pair = wd_pair + 1;
            end
        end else begin
            wc_n = 0; wd_n = 0; wd_pair = 0;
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
    task automatic init_win;
        integer bi;
        begin
            for (bi = 0; bi < WSZ; bi = bi + 1) begin u_model.mem[WB + bi] = pat(WB + bi); wref[bi] = pat(WB + bi); end
        end
    endtask
    task automatic clear_script;
        integer i;
        begin
            n_t = 0; n_issued = 0; n_done = 0; run = 1'b0; a_v = 1'b0; d_v = 1'b0; a_ctr = 0; idle_left = 0; sb_scan = 0;
            for (i = 0; i < NT; i = i + 1) begin x_issued[i] = 1'b0; x_legal[i] = 1'b0; x_rerr[i] = 1'b0; x_done[i] = 1'b0; x_matched[i] = 1'b0; end
        end
    endtask
    task automatic add_t(input [31:0] a, input wr, input [2:0] sz, input [63:0] wd, input [1:0] tr, input [3:0] idl);
        begin
            t_addr[n_t] = a; t_wr[n_t] = wr; t_size[n_t] = sz; t_wd[n_t] = wd; t_trans[n_t] = tr; t_idle[n_t] = idl; t_ferr[n_t] = 1'b0;
            n_t = n_t + 1;
        end
    endtask
    task automatic check_mem(input [8*24-1:0] what);
        integer bi, bad;
        begin
            bad = 0;
            for (bi = 0; bi < MEMB; bi = bi + 1) begin
                if ((bi >= WB && bi < WB + WSZ) || (bi % 101) == 0) begin
                    if (u_model.mem[bi] !== ref_beat(bi)) begin
                        bad = bad + 1;
                        if (bad <= 3) $display("MEM MISMATCH (%0s) beat=%0h got=%064h exp=%064h", what, bi, u_model.mem[bi], ref_beat(bi));
                    end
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
    function automatic [31:0] rnd_addr(input [31:0] r, input integer region);   // region 0: window, 1: read-only area
        begin
            rnd_addr = (region == 0) ? ((WB + (r[27:16] % WSZ)) << 5) | {27'd0, r[4:0]}
                                     : ((r[27:16] % 8192) << 5) | {27'd0, r[4:0]};
        end
    endfunction

    // ================================================================== tests
    integer i, j, k, t, nerr_before, kind, dly;
    reg [31:0] r;
    reg [63:0] w64, d1, d2;
    reg [31:0] addr_x, addr_y;
    integer only, verbose;
    task automatic one_shot(input [31:0] a, input wr, input [2:0] sz, input [63:0] wd, input integer budget);
        begin
            clear_script; add_t(a, wr, sz, wd, 2'b10, 0); start_script; wait_script(budget);
        end
    endtask
    initial begin
        if (!$value$plusargs("ONLY=%d", only)) only = 0;
        if (!$value$plusargs("VERBOSE=%d", verbose)) verbose = 0;
        clear_script;
        for (i = 0; i < NT; i = i + 1) begin x_rd[i] = 0; x_wdat[i] = 0; x_be[i] = 0; x_bi[i] = 0; t_ferr[i] = 0; end
        #1;
        init_mem;
        hresetn = 1'b0; drst_n = 1'b0;
        repeat (8) @(posedge hclk);
        repeat (3) @(posedge dclk);
        drst_n = 1'b1;
        repeat (3) @(posedge hclk);
        hresetn = 1'b1;
        repeat (60) @(posedge hclk);               // let the link-reset stretch and quiet periods expire

        // =========== B1: lane coverage - every 32-bit and 64-bit position of several beats, write then read back
        if (only == 0 || only == 1) begin
        $display("B1 lane coverage");
        clear_script;
        for (k = 0; k < 6; k = k + 1) begin
            for (j = 0; j < 8; j = j + 1) begin
                rnd(r); add_t((WB + 10 + k) * 32 + j * 4, 1, 3'b010, {r, r ^ 32'hFFFF_FFFF}, 2'b10, 0);        // 32-bit writes
            end
            for (j = 0; j < 8; j = j + 1) add_t((WB + 10 + k) * 32 + j * 4, 0, 3'b010, 64'd0, 2'b10, 0);        // 32-bit reads
            for (j = 0; j < 4; j = j + 1) add_t((WB + 10 + k) * 32 + j * 8, 0, 3'b011, 64'd0, 2'b10, 0);        // 64-bit reads
            for (j = 0; j < 4; j = j + 1) begin
                rnd(r); w64 = {r, ~r};
                add_t((WB + 20 + k) * 32 + j * 8, 1, 3'b011, w64, 2'b10, 0);                                    // 64-bit writes
            end
            for (j = 0; j < 8; j = j + 1) add_t((WB + 20 + k) * 32 + j * 4, 0, 3'b010, 64'd0, 2'b10, 0);        // 32-bit reads of them
        end
        for (j = 0; j < 8; j = j + 1) add_t(j * 4 + 32 * 5, 0, 3'b010, 64'd0, 2'b10, 0);                      // read-only area
        start_script; wait_script(60000);
        check_mem("B1");
        check_clean;
        end

        // =========== B2: illegal accesses get the two-cycle ERROR and never reach the DDR
        if (only == 0 || only == 2) begin
        $display("B2 illegal accesses");
        clear_script;
        nerr_before = n_err_resp;
        for (k = 0; k < 40; k = k + 1) begin
            rnd(r);
            case (k % 8)
                0: add_t(((WB + 40) * 32) + (r[4:0]), r[5], 3'b000, {r, r}, 2'b10, r[7:6]);                 // byte
                1: add_t(((WB + 40) * 32) + {r[4:1], 1'b0}, r[5], 3'b001, {r, r}, 2'b10, 0);                 // halfword
                2: add_t(((WB + 40) * 32) + 32'd5, r[5], 3'b010, {r, r}, 2'b10, 0);                           // word, addr[0]
                3: add_t(((WB + 40) * 32) + 32'd10, r[5], 3'b010, {r, r}, 2'b10, 0);                          // word, addr[1]
                4: add_t(((WB + 40) * 32) + 32'd4, r[5], 3'b011, {r, r}, 2'b10, 0);                           // dword, addr[2]
                5: add_t(((WB + 40) * 32) + 32'd9 + {r[1:0]}, r[5], 3'b011, {r, r}, 2'b10, 0);                // dword, addr[1:0]
                6: add_t(((WB + 40) * 32), r[5], 3'b100 | r[7:6], {r, r}, 2'b10, 0);                          // 128..1024-bit
                default: add_t(((WB + 40) * 32) + 32'd8, r[5], 3'b111, {r, r}, 2'b10, 0);
            endcase
            // a legal access right behind (back to back) proves the error does not disturb the stream
            rnd(r);
            if (r[9]) add_t(((WB + 41 + (k % 5)) * 32) + (r[2] ? 32'd8 : 32'd0), r[8], 3'b011, {r, ~r}, 2'b10, 0);
            else      add_t(((WB + 41 + (k % 5)) * 32) + {r[4:2], 2'b00}, r[8], 3'b010, {r, ~r}, 2'b10, 0);
        end
        start_script; wait_script(60000);
        check(n_err_resp - nerr_before == 40, "B2 every illegal access answered with ERROR");
        check_mem("B2");
        check_clean;
        end

        // =========== B3: back-to-back pipelined traffic (overlapped address phases, SEQ/NONSEQ, IDLE/BUSY gaps)
        if (only == 0 || only == 3) begin
        $display("B3 pipelined random traffic");
        for (t = 0; t < 4; t = t + 1) begin
            rng = 32'h6C078965 + t * 32'h1000193;
            clear_script;
            for (k = 0; k < 600; k = k + 1) begin
                rnd(r);
                kind = r[7:4];
                if (kind == 0)      add_t(rnd_addr(r, 0) | 32'd1, r[8], 3'b010, {r, ~r}, 2'b10, 0);                  // misaligned word
                else if (kind == 1) add_t(rnd_addr(r, 0), r[8], r[9] ? 3'b000 : 3'b001, {r, ~r}, 2'b10, 0);        // byte / halfword
                else begin
                    j = r[9] ? 3 : 2;                                                                                // dword / word
                    addr_x = rnd_addr(r, r[12]) & ~((j == 3) ? 32'h7 : 32'h3);
                    add_t(addr_x, r[12] ? 1'b0 : r[8], j[2:0], {r ^ 32'h9E3779B9, r},
                          (r[3:2] == 2'b00) ? 2'b11 : 2'b10, (t >= 2 && r[15:13] == 3'd0) ? (r[19:16] % 4) : 4'd0);
                end
            end
            start_script; wait_script(400000);
            check_mem("B3");
            check_clean;
        end
        $display("MEASURE B3: %0d AHB transfers so far (%0d OKAY, %0d ERROR), max wait states %0d hclk cycles, native reads=%0d writes=%0d",
                 n_done, n_ok_resp, n_err_resp, max_wait, n_nat_rd, n_nat_wr);
        end

        // =========== B4: master cancels the next transfer after the first ERROR cycle
        if (only == 0 || only == 4) begin
        $display("B4 error with cancelled next transfer");
        cancel_on_err = 50;
        rng = 32'h13572468;
        clear_script;
        for (k = 0; k < 120; k = k + 1) begin
            rnd(r);
            if (k % 3 == 0) add_t(((WB + 60) * 32) + 32'd2, r[5], 3'b010, {r, r}, 2'b10, 0);
            else            add_t(((WB + 60 + (k % 7)) * 32) + (r[2] ? 32'd4 : 32'd0), r[3], 3'b010, {r, ~r}, 2'b10, 0);
        end
        start_script; wait_script(200000);
        cancel_on_err = 0;
        check_mem("B4");
        check_clean;
        end

        // =========== B5: DDR stalled -> timeout ERROR, fail-fast while the late response is outstanding, recovery
        if (only == 0 || only == 5) begin
        $display("B5 timeout, fail-fast and recovery");
        for (k = 0; k < 2; k = k + 1) begin
            clear_script;
            if (k == 0) begin
                add_t((WB + 80) * 32 + 8, 0, 3'b011, 64'd0, 2'b10, 0);                    // read: times out
            end else begin
                rnd(r); d1 = {r, ~r};
                add_t((WB + 82) * 32 + 16, 1, 3'b011, d1, 2'b10, 0);                       // write: times out, lands late
            end
            add_t((WB + 81) * 32, 0, 3'b010, 64'd0, 2'b10, 0);                              // fail-fast while the first is outstanding
            add_t((WB + 81) * 32 + 4, 0, 3'b010, 64'd0, 2'b10, 1);                         // and another one
            t_ferr[0] = 1'b1; t_ferr[1] = 1'b1; t_ferr[2] = 1'b1;
            u_model.stall_all = 1'b1;                                                      // the DDR3 stops answering
            j = hcyc;
            start_script;
            t = 0;
            while (n_done < 3 && t < 4 * TMO + 400) begin @(posedge hclk); t = t + 1; end
            $display("  [%0s] 3 transfers answered=%0d after %0d hclk cycles (TIMEOUT=%0d)", k ? "write" : "read", n_done, t, TMO);
            check(n_done == 3, "B5 a stalled DDR does not hang the bus");
            check(t < TMO + 150 + 80, "B5 first transfer fails after about one timeout, the others fail fast");
            run = 1'b0;
            repeat (30) @(posedge hclk);
            // the late response is outstanding: a new transfer is refused at once
            clear_script;
            add_t((WB + 83) * 32, 0, 3'b011, 64'd0, 2'b10, 0); t_ferr[0] = 1'b1;
            start_script; t = 0;
            while (n_done < 1 && t < 100) begin @(posedge hclk); t = t + 1; end
            check(n_done == 1 && t < 40, "B5 fail-fast: refused within a few cycles while the DDR is hung");
            run = 1'b0;
            sb_en = 1'b0;                                                                  // the abandoned transfer now executes late
            u_model.stall_all = 1'b0;                                                      // DDR3 answers again
            repeat (300) @(posedge hclk);                                                  // late request completes, handshake returns to zero
            sb_en = 1'b1;
            clear_script;
            for (j = 0; j < 12; j = j + 1) begin
                rnd(r);
                add_t((WB + 84 + (j % 4)) * 32 + ((j % 2) ? 8 : 0), j % 3 == 0, 3'b011, {r, ~r}, 2'b10, 0);
            end
            // read back what the abandoned write wrote late (the DDR did perform it)
            add_t((WB + 82) * 32 + 16, 0, 3'b011, 64'd0, 2'b10, 0);
            start_script; wait_script(60000);
            check(n_ok_resp > 0, "B5 bridge recovered");
            check_mem("B5");
            check_clean;
        end
        end

        // =========== B6: resets in the middle of transfers: no hang, no replay of a stale write, no stale response
        if (only == 0 || only == 6) begin
        $display("B6 resets in flight");
        relax_resp = 1'b0;
        for (k = 0; k < 63; k = k + 1) begin
            rng = 32'hBEEF0000 + k * 32'h45D9F3B;
            kind = k % 3;                 // 0: hresetn only, 1: DDR side only, 2: both
            dly  = k / 3;                 // reset offset after the transfer starts (hclk cycles), every value 0..20 for each kind
            addr_x = (WB + 100 + (k % 8)) * 32 + 8;
            addr_y = (WB + 120 + (k % 8)) * 32 + 8;
            // stage 1: a write (to addr_x) and a read (of addr_y) in flight, then a reset
            if (verbose) $display("  B6 k=%0d kind=%0d dly=%0d hcyc=%0d", k, kind, dly, hcyc);
            clear_script;
            rnd(r); d1 = {r, ~r};
            if (k % 2) add_t(addr_x, 1, 3'b011, d1, 2'b10, 0);       // stale-write replay candidate
            else       add_t(addr_x, 0, 3'b011, 64'd0, 2'b10, 0);
            add_t(addr_y, 0, 3'b011, 64'd0, 2'b10, 0);                // stale-response candidate
            relax_resp = 1'b1;
            sb_en = 1'b0;
            start_script;
            repeat (dly) @(posedge hclk);
            // resets change on the falling edge of their own clock and last at least one full clock
            case (kind)
                0: begin @(negedge hclk); hresetn = 1'b0; repeat (1 + k % 5) @(negedge hclk); hresetn = 1'b1; end
                1: begin @(negedge dclk); drst_n = 1'b0; repeat (1 + k % 4) @(negedge dclk); drst_n = 1'b1; end
                default: begin
                    @(negedge hclk); hresetn = 1'b0; drst_n = 1'b0;
                    repeat (1 + k % 4) @(negedge hclk); hresetn = 1'b1;
                    repeat (k % 3) @(negedge dclk); drst_n = 1'b1;      // the DDR side may stay in reset a little longer
                end
            endcase
            // hclk-side logic and the master are restarted together by the testbench for kind 0 / 2
            t = 0;
            while ((n_done < n_issued || a_v || d_v) && t < 3000) begin @(posedge hclk); t = t + 1; end
            check(t < 3000, "B6 no AHB transfer is left hanging by a reset");
            run = 1'b0;
            repeat (100) @(posedge hclk);                             // reset stretch / quiet time
            relax_resp = 1'b0;
            sb_en = 1'b1;
            // the DDR image: the write of stage 1 may or may not have landed; reload the CPU window so
            // later checks are exact
            init_win;
            // stage 2: new write to the same beat with different data (OKAY), long pause, read back twice
            clear_script;
            rnd(r); d2 = {~r, r};
            add_t(addr_x, 1, 3'b011, d2, 2'b10, 0);
            add_t(addr_y, 0, 3'b011, 64'd0, 2'b10, 0);                // must return addr_y's own data
            start_script; wait_script(20000);
            repeat (200) @(posedge hclk);                             // a stale replay of d1 would land here
            clear_script;
            add_t(addr_x, 0, 3'b011, 64'd0, 2'b10, 0);
            start_script; wait_script(20000);
            check_mem("B6");
        end
        check_clean;
        end

        // =========== B6b: the AHB side is reset while a read is in flight on the DDR side and the CPU immediately
        // issues new transfers: those must complete with their own, correct data (no stale acknowledge)
        if (only == 0 || only == 6) begin
        $display("B6b hclk reset with immediate relaunch");
        for (k = 0; k < 50; k = k + 1) begin
            rng = 32'hFACE0000 + k * 32'h3C6EF35F;
            dly = k / 2;                                              // reset offset, hclk cycles after the old transfer started
            clear_script;
            add_t((WB + 140 + (k % 8)) * 32 + ((k % 2) ? 8 : 0), 0, 3'b011, 64'd0, 2'b10, 0);        // the old read
            relax_resp = 1'b1; sb_en = 1'b0;
            start_script;
            repeat (dly) @(posedge hclk);
            @(negedge hclk); hresetn = 1'b0;
            @(negedge hclk); hresetn = 1'b1;                          // one-cycle system reset of the AHB side
            relax_resp = 1'b0;
            clear_script;                                             // the old transfer was dropped by the master reset
            for (j = 0; j < 3; j = j + 1) begin
                add_t((WB + 160 + (k % 8) + j) * 32 + 16 * (j % 2), 0, 3'b011, 64'd0, 2'b10, 0);      // new reads of other beats
            end
            start_script; wait_script(20000);                         // strict: OKAY with the right data
            repeat (60) @(posedge hclk);
            sb_en = 1'b1;
        end
        check_clean;
        end

        $display("TB_P10_AHBCDC: %0s checks=%0d errors=%0d (hclk %0.2f ns, dclk %0.2f ns, phase %0.2f ns)",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors, hp, dp, ph);
        $finish;
    end
    initial begin
        #400_000_000;
        $display("TB_P10_AHBCDC: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $finish;
    end
endmodule
