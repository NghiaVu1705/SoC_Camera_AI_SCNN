`timescale 1ns/1ps
// tb_eits_p10_ddr_arb - self-checking unit TB of eits_p10_ddr_arb (P8-03b, P8-03d).
//
// DDR = Verification/soc_sim/models/ddr3_native_model.v (executable standard,
// instantiated unmodified; knobs are written through hierarchical names).
// Everything the DUT is checked against is computed here, independently:
//   * reference memory      : hash pattern pat(beat) + per-client write
//                             reference arrays updated from the TB's own writes;
//   * native-bus scoreboard : every accepted command is matched, per client and
//                             in order, with the (cmd, beat address) the TB asked
//                             for; accepted write data is matched (data, mask =
//                             ~byte-enable) with the command it pairs with
//                             (k-th data <-> k-th write command, as the IP does);
//   * protocol monitor      : cmd in {0,1}, mi_addr[2:0] = 0, wr_data_end =
//                             wr_data_en, hold-until-accepted, no X;
//   * end-of-phase memory compare of all 6 MiB against the reference.
// Fixed seeds only.  Prints "TB_P10_DDRARB: PASS checks=N errors=0" or FAIL.
//
// Address plan (beat index, 32 B): RO0 0x00000.. (client 0 reads), RO2 0x04000..
// (client 2), RO4 0x0C000.. (client 4), W1 0x10000.. (client 1 writes), W3
// 0x11000.. (client 3), W4 0x12000.. (client 4 writes + read back).
module tb_eits_p10_ddr_arb;
    parameter integer WST4D = 2;                     // CPU write staging depth of the DUT (the subsystem uses 1)
    parameter integer RQAW  = 6;                     // route-queue address width of the DUT (2**RQAW outstanding reads)
    // ------------------------------------------------------------------ clock / reset
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    integer checks = 0;
    integer errors = 0;
    task automatic check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                if (errors < 40) $display("FAIL: %0s at cyc=%0d", msg, cyc);
            end
        end
    endtask

    // ------------------------------------------------------------------ PRNG (xorshift32, simulator independent)
    reg [31:0] rng = 32'h2545F491;
    integer seed_x = 0;                              // soak runs: +SEEDX=<n> xors n into every fixed seed (0 = regression seeds)
    task automatic rnd(output [31:0] v);
        reg [31:0] x;
        begin
            x = rng; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); rng = x; v = x;
        end
    endtask
    function automatic integer rnd_n(input integer n);   // never used with concurrent callers across delays
        reg [31:0] x;
        begin
            x = rng; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); rng = x;
            rnd_n = (x >> 4) % n;
        end
    endfunction

    // ------------------------------------------------------------------ reference pattern
    function automatic [31:0] h32(input [31:0] x);
        reg [31:0] v;
        begin
            v = x * 32'h9E3779B1; v = v ^ (v >> 15); v = v * 32'h85EBCA6B; v = v ^ (v >> 13);
            h32 = v;
        end
    endfunction
    function automatic [255:0] pat(input [31:0] bi);
        integer w;
        reg [255:0] r;
        begin
            for (w = 0; w < 8; w = w + 1) r[32*w +: 32] = h32(bi * 8 + w + 32'h1357_9BDF);
            pat = r;
        end
    endfunction

    localparam integer RO0 = 32'h00000, RO2 = 32'h04000, RO4 = 32'h0C000;
    localparam integer W1  = 32'h10000, W3  = 32'h11000, W4  = 32'h12000;
    localparam integer WSZ = 4096;
    localparam integer MEMB = 196608;               // model window (beats)

    reg [255:0] wref [0:3*WSZ-1];                   // write references (W1, W3, W4)
    function automatic integer wref_ix(input integer bi);
        begin
            if (bi >= W1 && bi < W1 + WSZ)      wref_ix = bi - W1;
            else if (bi >= W3 && bi < W3 + WSZ) wref_ix = WSZ + bi - W3;
            else if (bi >= W4 && bi < W4 + WSZ) wref_ix = 2*WSZ + bi - W4;
            else wref_ix = -1;
        end
    endfunction
    function automatic [255:0] ref_read(input integer bi);
        integer ix;
        begin
            ix = wref_ix(bi);
            ref_read = (ix >= 0) ? wref[ix] : pat(bi);
        end
    endfunction
    task automatic ref_write(input integer bi, input [255:0] d, input [31:0] be);
        integer ix, b;
        reg [255:0] cur;
        begin
            ix = wref_ix(bi);
            if (ix >= 0) begin
                cur = wref[ix];
                for (b = 0; b < 32; b = b + 1) if (be[b]) cur[8*b +: 8] = d[8*b +: 8];
                wref[ix] = cur;
            end else begin
                $display("TB ERROR: write outside write regions bi=%0h", bi);
                errors = errors + 1;
            end
        end
    endtask

    // region owner of a beat for scoreboard classification (-1 = none)
    function automatic integer region_client(input integer bi);
        begin
            if (bi >= RO0 && bi < RO0 + 32'h4000)      region_client = 0;
            else if (bi >= RO2 && bi < RO2 + 32'h8000) region_client = 2;
            else if (bi >= RO4 && bi < RO4 + 32'h4000) region_client = 4;
            else if (bi >= W1 && bi < W1 + WSZ)        region_client = 1;
            else if (bi >= W3 && bi < W3 + WSZ)        region_client = 3;
            else if (bi >= W4 && bi < W4 + WSZ)        region_client = 4;
            else region_client = -1;
        end
    endfunction

    // ------------------------------------------------------------------ DUT and model
    reg  [4:0]    req_valid = 5'd0;
    wire [4:0]    req_ready;
    reg  [4:0]    req_write = 5'd0;
    reg  [159:0]  req_addr  = 160'd0;
    reg  [39:0]   req_beats = 40'd0;
    reg  [39:0]   req_tag   = 40'd0;
    reg  [4:0]    wdata_valid = 5'd0;
    wire [4:0]    wdata_ready;
    reg  [1279:0] wdata = 1280'd0;
    reg  [159:0]  wmask = 160'd0;
    wire [4:0]    rdata_valid;
    reg  [4:0]    rdata_ready = 5'h1F;
    wire [1279:0] rdata;
    wire [4:0]    rdata_last;
    wire [39:0]   rdata_tag;
    wire [4:0]    rsp_done;
    wire [39:0]   rsp_tag;

    wire [2:0]    mi_cmd;
    wire          mi_cmd_en;
    wire [28:0]   mi_addr;
    wire          mi_cmd_ready, mi_wr_data_rdy;
    wire [255:0]  mi_wr_data;
    wire          mi_wr_data_en, mi_wr_data_end;
    wire [31:0]   mi_wr_data_mask;
    wire [255:0]  mi_rd_data;
    wire          mi_rd_data_valid, mi_rd_data_end;
    wire          mi_burst;
    wire [4:0]    busy, grant;
    wire [39:0]   credits;
    wire [3:0]    err;

    eits_p10_ddr_arb #(.WST4_DEPTH(WST4D), .RQ_AW(RQAW)) u_dut (
        .clk(clk), .rst_n(rst_n),
        .req_valid(req_valid), .req_ready(req_ready), .req_write(req_write),
        .req_addr(req_addr), .req_beats(req_beats), .req_tag(req_tag),
        .wdata_valid(wdata_valid), .wdata_ready(wdata_ready), .wdata(wdata), .wmask(wmask),
        .rdata_valid(rdata_valid), .rdata_ready(rdata_ready), .rdata(rdata),
        .rdata_last(rdata_last), .rdata_tag(rdata_tag),
        .rsp_done(rsp_done), .rsp_tag(rsp_tag),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr),
        .mi_cmd_ready(mi_cmd_ready), .mi_wr_data_rdy(mi_wr_data_rdy),
        .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
        .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid),
        .mi_rd_data_end(mi_rd_data_end), .mi_burst(mi_burst),
        .busy(busy), .grant(grant), .credits(credits), .err(err));

    ddr3_native_model #(.SEED(32'h1BAD_B002), .P_CMD(200), .P_DATA(200), .LAT_MIN(9), .LAT_MAX(21),
                        .REF_PERIOD(780), .REF_LEN(26), .MEM_BEATS(196608)) u_model (
        .clk(clk), .rst_n(rst_n),
        .cmd(mi_cmd), .cmd_en(mi_cmd_en), .addr(mi_addr), .cmd_ready(mi_cmd_ready),
        .wr_data_rdy(mi_wr_data_rdy), .wr_data(mi_wr_data), .wr_data_en(mi_wr_data_en),
        .wr_data_end(mi_wr_data_end), .wr_data_mask(mi_wr_data_mask),
        .rd_data(mi_rd_data), .rd_data_valid(mi_rd_data_valid), .rd_data_end(mi_rd_data_end));

    task set_model(input integer pc, input integer pd, input integer lmin, input integer lmax,
                   input integer refresh_on, input integer md);
        begin
            u_model.p_cmd = pc; u_model.p_data = pd;
            u_model.lat_min = lmin; u_model.lat_max = lmax;
            u_model.ref_on = (refresh_on != 0);
            u_model.mode = md;
        end
    endtask

    // ------------------------------------------------------------------ script, rings and counters
    localparam integer NS   = 1024;                 // script entries per client
    localparam integer RING = 4096;

    reg [25:0] s_ad   [0:5*NS-1];
    reg [7:0]  s_nb   [0:5*NS-1];
    reg [15:0] s_gap  [0:5*NS-1];
    reg        s_wr   [0:5*NS-1];
    reg [1:0]  s_mode [0:5*NS-1];                   // write data timing: 0 with request, 1 after, 2 before
    reg [3:0]  s_dly  [0:5*NS-1];
    reg [2:0]  s_be   [0:5*NS-1];                   // 0 full, 1 random 4/8-byte lane, 2 random bytes, 3 single byte, 4 16-byte half, 5 alternate bytes, 6 one 4-byte word, 7 no byte
    reg        s_wait [0:5*NS-1];                   // wait for completion before the next request
    reg [4:0]  s_lowb [0:5*NS-1];                   // junk in byte address bits [4:0] (must be ignored)
    integer    sn     [0:4];

    // read expectation ring: beat address, tag, last
    reg [25:0] rx_ad  [0:5*RING-1];
    reg [7:0]  rx_tg  [0:5*RING-1];
    reg        rx_ls  [0:5*RING-1];
    reg        rx_fs  [0:5*RING-1];                 // first beat of its request
    reg [255:0] rx_dat [0:5*RING-1];                // expected data, snapshot at issue time
    integer    rx_t0  [0:5*RING-1];                 // cycle the request was presented
    integer    dn_t0  [0:5*RING-1];
    reg        dn_fin [0:5*RING-1];                 // completion already seen
    reg        dn_rd  [0:5*RING-1];                 // completion expectation belongs to a read request
    integer    dn_nb  [0:5*RING-1];                 // beats of the request
    integer    wpair [0:4];                         // write beats of the client with command AND data accepted by the IP
    integer    wdone_beats [0:4];                   // beats of completed write requests
    integer    lb_cyc [0:5*RING-1];                 // cycle of the last-beat transfer of each read request
    integer    lb_h [0:4];  integer lb_t [0:4];
    integer    rx_h [0:4];  integer rx_t [0:4];
    // completion expectation ring: tag
    reg [7:0]  dn_tg  [0:5*RING-1];
    integer    dn_h [0:4];  integer dn_t [0:4];
    // native command expectation ring: {cmd, beat address}
    reg [26:0] ec_v   [0:5*RING-1];
    integer    ec_h [0:4];  integer ec_t [0:4];
    // write data: presentation ring (data, byte enable, earliest cycle)
    reg [255:0] wd_d  [0:5*RING-1];
    reg [31:0]  wd_m  [0:5*RING-1];
    integer     wd_ok [0:5*RING-1];
    integer     wd_h [0:4];  integer wd_t [0:4];
    // write data: monitor expectation ring (same beats, consumed when paired)
    reg [255:0] ew_d  [0:5*RING-1];
    reg [31:0]  ew_m  [0:5*RING-1];
    integer     ew_h [0:4];  integer ew_t [0:4];

    integer iss_cnt [0:4];                          // requests issued
    integer done_cnt [0:4];                         // rsp_done seen
    reg [4:0] thr_done;
    reg abort = 1'b0;
    reg phase_end = 1'b0;
    reg sb_en = 1'b1;                               // native scoreboard enabled
    integer stall_pct [0:4];                        // rdata_ready low probability (%)
    integer dstall_pct [0:4];                       // write data presentation stall probability (%)

    integer ci;
    task clear_all;
        begin
            for (ci = 0; ci < 5; ci = ci + 1) begin
                sn[ci] = 0; rx_h[ci] = 0; rx_t[ci] = 0; dn_h[ci] = 0; dn_t[ci] = 0;
                lb_h[ci] = 0; lb_t[ci] = 0; wpair[ci] = 0; wdone_beats[ci] = 0;
                ec_h[ci] = 0; ec_t[ci] = 0; wd_h[ci] = 0; wd_t[ci] = 0; ew_h[ci] = 0; ew_t[ci] = 0;
                iss_cnt[ci] = 0; done_cnt[ci] = 0; stall_pct[ci] = 0; dstall_pct[ci] = 0;
            end
        end
    endtask

    task automatic script_add(input integer c, input integer ad, input integer nb, input integer gap,
                    input integer wr, input integer mode, input integer dly, input integer be,
                    input integer waitc);
        integer ix;
        begin
            ix = c*NS + sn[c];
            s_ad[ix] = ad; s_nb[ix] = nb; s_gap[ix] = gap; s_wr[ix] = wr; s_mode[ix] = mode;
            s_dly[ix] = dly; s_be[ix] = be; s_wait[ix] = waitc; s_lowb[ix] = 5'd0;
            sn[c] = sn[c] + 1;
        end
    endtask

    // data of write beat b of script entry i of client c, and its byte enable
    function automatic [255:0] wdat_fn(input integer c, input integer i, input integer b);
        integer w;
        reg [255:0] r;
        begin
            for (w = 0; w < 8; w = w + 1)
                r[32*w +: 32] = h32((c * 32'h10001 + i) * 32'h3D4D51CB + b * 8 + w + rng[3:0]);
            wdat_fn = r;
        end
    endfunction
    function automatic [31:0] be_fn(input integer mode, input integer i, input integer b);
        reg [31:0] x;
        integer ln;
        begin
            x = h32(i * 32'h7F4A7C15 + b * 32'h2C1B3C6D + mode);
            case (mode)
                0: be_fn = 32'hFFFF_FFFF;
                1: begin
                    ln = x[2:0];
                    if (x[3]) be_fn = 32'h0000_000F << {ln[2:0], 2'b00};
                    else      be_fn = 32'h0000_00FF << {ln[1:0], 3'b000};
                end
                2: be_fn = x | (32'h1 << x[28:24]);
                3: be_fn = 32'h1 << ((i * 5 + b) % 32);
                4: be_fn = ((i + b) % 2) ? 32'hFFFF_0000 : 32'h0000_FFFF;
                5: be_fn = ((i + b) % 2) ? 32'hAAAA_AAAA : 32'h5555_5555;
                6: be_fn = 32'h0000_000F << (4 * ((i + 3 * b) % 8));
                default: be_fn = 32'h0000_0000;
            endcase
        end
    endfunction

    // ------------------------------------------------------------------ client request thread
    task automatic client_req(input integer c);
        integer i, b, ix, nb, g, ring_ix;
        reg wr;
        reg [31:0] r;
        reg [255:0] d;
        reg [31:0] be;
        reg [25:0] bi;
        begin
            for (i = 0; i < sn[c] && !abort; i = i + 1) begin
                ix = c*NS + i;
                nb = s_nb[ix]; wr = s_wr[ix];
                for (g = 0; g < s_gap[ix]; g = g + 1) @(posedge clk);
                // expectations (decided before the request is shown)
                for (b = 0; b < nb; b = b + 1) begin
                    bi = s_ad[ix] + b;
                    ring_ix = c*RING + (ec_t[c] % RING);
                    ec_v[ring_ix] = {wr ? 1'b0 : 1'b1, bi};
                    ec_t[c] = ec_t[c] + 1;
                    if (!wr) begin
                        ring_ix = c*RING + (rx_t[c] % RING);
                        rx_ad[ring_ix] = bi; rx_tg[ring_ix] = i[7:0] ^ c[7:0]; rx_ls[ring_ix] = (b == nb - 1);
                        rx_fs[ring_ix] = (b == 0); rx_dat[ring_ix] = ref_read(bi); rx_t0[ring_ix] = cyc;
                        rx_t[c] = rx_t[c] + 1;
                    end
                end
                ring_ix = c*RING + (dn_t[c] % RING);
                dn_tg[ring_ix] = i[7:0] ^ c[7:0]; dn_t0[ring_ix] = cyc; dn_rd[ring_ix] = !wr; dn_fin[ring_ix] = 1'b0; dn_nb[ring_ix] = nb;
                dn_t[c] = dn_t[c] + 1;
                if (wr && s_mode[ix] != 1) begin
                    for (b = 0; b < nb; b = b + 1) begin
                        d = wdat_fn(c, i, b); be = be_fn(s_be[ix], i, b);
                        ring_ix = c*RING + (wd_t[c] % RING);
                        wd_d[ring_ix] = d; wd_m[ring_ix] = be; wd_ok[ring_ix] = cyc;
                        wd_t[c] = wd_t[c] + 1;
                        ring_ix = c*RING + (ew_t[c] % RING);
                        ew_d[ring_ix] = d; ew_m[ring_ix] = be; ew_t[c] = ew_t[c] + 1;
                        ref_write(s_ad[ix] + b, d, be);
                    end
                    if (s_mode[ix] == 2) repeat (s_dly[ix]) @(posedge clk);
                end
                // present the request (not after an abort: this thread may have slept through it in a gap)
                if (!abort) begin
                    req_valid[c] <= 1'b1;
                    req_write[c] <= wr;
                    req_addr[c*32 +: 32] <= ({6'd0, s_ad[ix]} << 5) | {27'd0, s_lowb[ix]};
                    req_beats[c*8 +: 8] <= nb[7:0];
                    req_tag[c*8 +: 8] <= i[7:0] ^ c[7:0];
                    @(posedge clk);
                    while (!req_ready[c] && !abort) @(posedge clk);
                    req_valid[c] <= 1'b0;
                end
                iss_cnt[c] = iss_cnt[c] + 1;
                if (wr && s_mode[ix] == 1) begin
                    for (b = 0; b < nb; b = b + 1) begin
                        d = wdat_fn(c, i, b); be = be_fn(s_be[ix], i, b);
                        ring_ix = c*RING + (wd_t[c] % RING);
                        wd_d[ring_ix] = d; wd_m[ring_ix] = be; wd_ok[ring_ix] = cyc + s_dly[ix];
                        wd_t[c] = wd_t[c] + 1;
                        ring_ix = c*RING + (ew_t[c] % RING);
                        ew_d[ring_ix] = d; ew_m[ring_ix] = be; ew_t[c] = ew_t[c] + 1;
                        ref_write(s_ad[ix] + b, d, be);
                    end
                end
                if (s_wait[ix]) begin
                    while (done_cnt[c] != iss_cnt[c] && !abort) @(posedge clk);
                end
            end
            thr_done[c] = 1'b1;
        end
    endtask

    // ------------------------------------------------------------------ client write-data generator (clocked)
    // Presents the beats of the data ring in order; a beat is held until accepted.
    always @(posedge clk) begin : wdat_gen
        integer c, ring_ix;
        reg [31:0] r;
        for (c = 1; c < 5; c = c + 1) begin
            if (c != 2) begin
                if (!rst_n || abort) begin
                    wdata_valid[c] <= 1'b0;
                end else begin
                    if (wdata_valid[c] && wdata_ready[c]) wd_h[c] = wd_h[c] + 1;      // accepted at this edge
                    ring_ix = c*RING + (wd_h[c] % RING);
                    if (wdata_valid[c] && !wdata_ready[c]) begin
                        // hold the presented beat
                    end else begin
                        rnd(r);
                        if (wd_h[c] != wd_t[c] && cyc >= wd_ok[ring_ix] && ((r[15:8] % 100) >= dstall_pct[c])) begin
                            wdata_valid[c] <= 1'b1;
                            wdata[c*256 +: 256] <= wd_d[ring_ix];
                            wmask[c*32 +: 32] <= wd_m[ring_ix];
                        end else begin
                            wdata_valid[c] <= 1'b0;
                        end
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------------ response side: random ready
    reg [31:0] rr;
    always @(posedge clk) begin : rdy_gen
        integer c;
        for (c = 1; c < 5; c = c + 1) begin
            rnd(rr);
            rdata_ready[c] <= ((rr[15:8] % 100) >= stall_pct[c]);
        end
        rdata_ready[0] <= 1'b1;
    end

    // ------------------------------------------------------------------ read data / completion checker
    integer rd_beats_seen [0:4];
    integer lat_rd_max [0:4];
    integer lat_done_max [0:4];
    integer t_last_done = 0;
    integer rdone_before_last_err = 0;
    reg     last_xfer [0:4];
    initial begin : init_last
        integer c;
        for (c = 0; c < 5; c = c + 1) begin last_xfer[c] = 1'b0; rd_beats_seen[c] = 0; lat_rd_max[c] = 0; lat_done_max[c] = 0; end
    end
    always @(posedge clk) begin : rd_check
        integer c, ring_ix, q, r;
        reg [255:0] expd;
        reg found;
        for (c = 0; c < 5; c = c + 1) begin
            if (rst_n && rdata_valid[c]) begin
                if (c == 0 || rdata_ready[c]) begin
                    if (rx_h[c] == rx_t[c]) begin
                        check(1'b0, "unexpected read data beat");
                    end else begin
                        ring_ix = c*RING + (rx_h[c] % RING);
                        expd = rx_dat[ring_ix];
                        check(rdata[c*256 +: 256] === expd, "read data mismatch");
                        if (rx_fs[ring_ix] && (cyc - rx_t0[ring_ix]) > lat_rd_max[c]) lat_rd_max[c] = cyc - rx_t0[ring_ix];
                        check(rdata_last[c] === rx_ls[ring_ix], "rdata_last wrong");
                        check(rdata_tag[c*8 +: 8] === rx_tg[ring_ix], "rdata_tag wrong");
                        if (rx_ls[ring_ix]) begin
                            lb_cyc[c*RING + (lb_t[c] % RING)] = cyc; lb_t[c] = lb_t[c] + 1;
                        end
                        rx_h[c] = rx_h[c] + 1;
                        rd_beats_seen[c] = rd_beats_seen[c] + 1;
                    end
                end
            end
            last_xfer[c] <= rst_n && rdata_valid[c] && (c == 0 || rdata_ready[c]) && rdata_last[c];
            if (rst_n && rsp_done[c]) begin
                // completions of a read and a later write of one client may swap (a write completes
                // sooner than an older read); within one direction they are in request order.
                found = 1'b0;
                for (q = dn_h[c]; q < dn_t[c] && !found; q = q + 1) begin
                    ring_ix = c*RING + (q % RING);
                    if (!dn_fin[ring_ix] && dn_tg[ring_ix] === rsp_tag[c*8 +: 8]) begin
                        found = 1'b1;
                        for (r = dn_h[c]; r < q; r = r + 1)
                            if (!dn_fin[c*RING + (r % RING)] && dn_rd[c*RING + (r % RING)] === dn_rd[ring_ix])
                                check(1'b0, "rsp_done out of order within one direction");
                        dn_fin[ring_ix] = 1'b1;
                        if ((cyc - dn_t0[ring_ix]) > lat_done_max[c]) lat_done_max[c] = cyc - dn_t0[ring_ix];
                        t_last_done = cyc;
                        if (!dn_rd[ring_ix]) begin
                            wdone_beats[c] = wdone_beats[c] + dn_nb[ring_ix];
                            check(wpair[c] >= wdone_beats[c], "write rsp_done before command and data were both accepted");
                        end
                        if (dn_rd[ring_ix]) begin
                            if (lb_h[c] == lb_t[c]) check(1'b0, "rsp_done before the last read beat");
                            else begin
                                check(cyc > lb_cyc[c*RING + (lb_h[c] % RING)], "rsp_done not after the last read beat");
                                lb_h[c] = lb_h[c] + 1;
                            end
                        end
                        done_cnt[c] = done_cnt[c] + 1;
                    end
                end
                check(found, "rsp_done without matching outstanding request/tag");
                while (dn_h[c] < dn_t[c] && dn_fin[c*RING + (dn_h[c] % RING)]) dn_h[c] = dn_h[c] + 1;
            end
        end
    end

    // ------------------------------------------------------------------ native-bus monitor and scoreboard
    reg         m_cmd_pend = 1'b0;  reg [2:0] m_cmd_q;  reg [28:0] m_addr_q;
    reg         m_dat_pend = 1'b0;  reg [255:0] m_data_q; reg [31:0] m_mask_q;
    integer n_cmd_rd = 0, n_cmd_wr = 0, n_dat = 0;      // totals since time 0 / last reset
    integer m_cmd_rd = 0, m_cmd_wr = 0;                 // measurement window (clear_counters)
    integer t_first_cmd = -1, t_last_cmd = -1;
    integer b_wr_commit = 0, b_wr_cmd = 0, b_tb_cmd_wr = 0;   // totals at the start of a run_phase
    integer full2_cyc = 0, full4_cyc = 0;               // coverage probes: cycles with the client-2 / client-4 response credit exhausted
    always @(posedge clk) begin
        if (u_dut.full2_q) full2_cyc = full2_cyc + 1;
        if (u_dut.full4_q) full4_cyc = full4_cyc + 1;
    end
    integer out_max = 0;                                // most reads in flight inside the IP model (measurement window)
    always @(posedge clk) begin
        if ((u_model.rq_wp - u_model.rq_rp) > out_max) out_max = u_model.rq_wp - u_model.rq_rp;
    end
    integer cmd_cls_cnt [0:4];
    integer cls_first [0:4];
    integer cls_last [0:4];
    // pairing of write commands and write data
    reg [2:0]   wc_cl [0:RING-1];
    integer     wc_n = 0, wdt_n = 0, pair_n = 0;
    reg [255:0] wdt_d [0:RING-1];
    reg [31:0]  wdt_m [0:RING-1];
    integer     run_len = 0, max_run0 = 0, max_run_be = 0;
    integer     last_be_cl = -1;
    initial begin : init_cls
        integer c;
        for (c = 0; c < 5; c = c + 1) begin cmd_cls_cnt[c] = 0; cls_first[c] = -1; cls_last[c] = -1; end
    end

    always @(posedge clk) begin : native_mon
        integer bi, cl, rix, pc, b;
        reg [255:0] ed;
        reg [31:0] eb;
        reg ok;
        if (rst_n) begin
            // ---- protocol checks
            if (mi_cmd_en) begin
                check(mi_cmd[2:1] === 2'b00, "native cmd outside {0,1}");
                check(mi_addr[2:0] === 3'b000, "native addr not beat aligned");
                check(^mi_addr !== 1'bx, "native addr X");
            end
            check(mi_wr_data_end === mi_wr_data_en, "wr_data_end != wr_data_en");
            check(mi_burst === 1'b1, "mi_burst not held 1");
            if (m_cmd_pend) begin
                check(mi_cmd_en && mi_cmd === m_cmd_q && mi_addr === m_addr_q, "cmd not held until accepted");
            end
            if (m_dat_pend) begin
                check(mi_wr_data_en && mi_wr_data === m_data_q && mi_wr_data_mask === m_mask_q,
                      "write data not held until accepted");
            end
            m_cmd_pend = mi_cmd_en && !mi_cmd_ready;
            m_cmd_q = mi_cmd; m_addr_q = mi_addr;
            m_dat_pend = mi_wr_data_en && !mi_wr_data_rdy;
            m_data_q = mi_wr_data; m_mask_q = mi_wr_data_mask;

            // ---- accepted command
            if (mi_cmd_en && mi_cmd_ready) begin
                bi = mi_addr[28:3];
                cl = region_client(bi);
                if (t_first_cmd < 0) t_first_cmd = cyc;
                t_last_cmd = cyc;
                if (mi_cmd == 3'b000) begin n_cmd_wr = n_cmd_wr + 1; m_cmd_wr = m_cmd_wr + 1; end else begin n_cmd_rd = n_cmd_rd + 1; m_cmd_rd = m_cmd_rd + 1; end
                if (cl >= 0) begin
                    cmd_cls_cnt[cl] = cmd_cls_cnt[cl] + 1;
                    if (cls_first[cl] < 0) cls_first[cl] = cyc;
                    cls_last[cl] = cyc;
                end
                if (cl == 2 || cl == 3) begin
                    if (cl == last_be_cl) run_len = run_len + 1; else begin run_len = 1; last_be_cl = cl; end
                    if (run_len > max_run_be) max_run_be = run_len;
                end else if (cl == 0 || cl == 1) begin
                    last_be_cl = -1; run_len = 0;
                end
                if (sb_en) begin
                    if (cl < 0) check(1'b0, "native cmd outside every region");
                    else if (ec_h[cl] == ec_t[cl]) check(1'b0, "unexpected native cmd");
                    else begin
                        rix = cl*RING + (ec_h[cl] % RING);
                        check(ec_v[rix] === {(mi_cmd == 3'b000) ? 1'b0 : 1'b1, bi[25:0]},
                              "native cmd/addr differs from request");
                        ec_h[cl] = ec_h[cl] + 1;
                    end
                end
                if (mi_cmd == 3'b000) begin
                    wc_cl[wc_n % RING] = (cl < 0) ? 3'd7 : cl[2:0];
                    wc_n = wc_n + 1;
                end
            end
            // ---- accepted write data
            if (mi_wr_data_en && mi_wr_data_rdy) begin
                n_dat = n_dat + 1;
                wdt_d[wdt_n % RING] = mi_wr_data; wdt_m[wdt_n % RING] = mi_wr_data_mask;
                wdt_n = wdt_n + 1;
            end
            // ---- pair k-th command with k-th data
            while (pair_n < wc_n && pair_n < wdt_n) begin
                pc = wc_cl[pair_n % RING];
                if (pc != 7) wpair[pc] = wpair[pc] + 1;
                if (sb_en && pc != 7) begin
                    if (ew_h[pc] == ew_t[pc]) check(1'b0, "write data without expectation");
                    else begin
                        rix = pc*RING + (ew_h[pc] % RING);
                        ed = ew_d[rix]; eb = ew_m[rix];
                        check(wdt_m[pair_n % RING] === ~eb, "native write mask != ~byte enable");
                        ok = 1'b1;
                        for (b = 0; b < 32; b = b + 1)
                            if (eb[b] && (wdt_d[pair_n % RING][8*b +: 8] !== ed[8*b +: 8])) ok = 1'b0;
                        check(ok, "native write data differs");
                        ew_h[pc] = ew_h[pc] + 1;
                    end
                end
                pair_n = pair_n + 1;
            end
        end else begin
            m_cmd_pend = 1'b0; m_dat_pend = 1'b0;
            wc_n = 0; wdt_n = 0; pair_n = 0;           // the IP queues are cleared by the same reset
        end
    end

    // ------------------------------------------------------------------ memory image
    task init_mem;
        integer bi;
        begin
            for (bi = 0; bi < MEMB; bi = bi + 1) u_model.mem[bi] = pat(bi);
            for (bi = 0; bi < WSZ; bi = bi + 1) begin
                wref[bi] = pat(W1 + bi); wref[WSZ + bi] = pat(W3 + bi); wref[2*WSZ + bi] = pat(W4 + bi);
            end
        end
    endtask
    task check_mem(input [8*40-1:0] what, input integer full);
        integer bi, bad;
        reg [255:0] expd;
        begin
            bad = 0;
            for (bi = 0; bi < MEMB; bi = bi + 1) begin
                if (full != 0 || (bi >= W1 && bi < W4 + WSZ) || (bi % 97) == 0) begin
                    expd = ref_read(bi);
                    if (u_model.mem[bi] !== expd) begin
                        bad = bad + 1;
                        if (bad <= 4) $display("MEM MISMATCH (%0s) beat=%0h got=%064h exp=%064h", what, bi, u_model.mem[bi], expd);
                    end
                end
            end
            checks = checks + 1;
            if (bad != 0) begin errors = errors + 1; $display("FAIL: memory compare (%0s) %0d beats differ", what, bad); end
        end
    endtask
    task check_model_clean;
        begin
            check(u_model.n_bad_cmd == 0, "model n_bad_cmd");
            check(u_model.n_oob == 0, "model n_oob");
            check(u_model.n_misal == 0, "model n_misal");
            check(u_model.n_end_bad == 0, "model n_end_bad");
            check(u_model.n_wc_over == 0, "model n_wc_over");
            check(u_model.n_wd_over == 0, "model n_wd_over");
            check(err === 4'd0, "arbiter sticky err flags");
        end
    endtask

    // ------------------------------------------------------------------ phase runner
    integer ph_start;
    task run_phase(input integer max_cycles, input [8*40-1:0] name);
        integer c, t, all_done;
        begin
            phase_end = 1'b0; abort = 1'b0;
            thr_done = 5'b11111;
            for (c = 0; c < 5; c = c + 1) if (sn[c] > 0) thr_done[c] = 1'b0;
            ph_start = cyc;
            b_wr_commit = u_model.n_wr_commit; b_wr_cmd = u_model.n_wr_cmd; b_tb_cmd_wr = n_cmd_wr;
            fork
                begin if (sn[0] > 0) client_req(0); end
                begin if (sn[1] > 0) client_req(1); end
                begin if (sn[2] > 0) client_req(2); end
                begin if (sn[3] > 0) client_req(3); end
                begin if (sn[4] > 0) client_req(4); end
                begin : waiter
                    t = 0; all_done = 0;
                    while (!all_done && t < max_cycles) begin
                        @(posedge clk); t = t + 1;
                        all_done = (&thr_done);
                        for (c = 0; c < 5; c = c + 1) begin
                            if (done_cnt[c] != iss_cnt[c]) all_done = 0;
                            if (rx_h[c] != rx_t[c]) all_done = 0;
                            if (wd_h[c] != wd_t[c]) all_done = 0;
                        end
                    end
                    check(all_done, "phase completes within the cycle budget");
                    if (!all_done) begin
                        $display("PHASE %0s TIMEOUT: issued=%0d/%0d/%0d/%0d/%0d done=%0d/%0d/%0d/%0d/%0d rx=%0d/%0d/%0d/%0d/%0d", name,
                            iss_cnt[0], iss_cnt[1], iss_cnt[2], iss_cnt[3], iss_cnt[4],
                            done_cnt[0], done_cnt[1], done_cnt[2], done_cnt[3], done_cnt[4],
                            rx_t[0]-rx_h[0], rx_t[1]-rx_h[1], rx_t[2]-rx_h[2], rx_t[3]-rx_h[3], rx_t[4]-rx_h[4]);
                        abort = 1'b1;
                    end
                    repeat (60) @(posedge clk);          // drain the pipeline, let monitors settle
                    phase_end = 1'b1;
                end
            join
            abort = 1'b0;
            @(posedge clk);
            check(busy === 5'd0, "busy returns to 0 at idle");
            // per-phase deltas: a reset in the middle of a previous phase (T10) can leave a command or a data
            // beat that was accepted at the reset edge without its partner, which shifts the running totals
            check((u_model.n_wr_commit - b_wr_commit) == (u_model.n_wr_cmd - b_wr_cmd) &&
                  (u_model.n_wr_cmd - b_wr_cmd) == (n_cmd_wr - b_tb_cmd_wr),
                  "model write commits == accepted write commands");
            for (c = 0; c < 5; c = c + 1) begin
                check(ec_h[c] == ec_t[c] || !sb_en, "all expected native commands observed");
                check(ew_h[c] == ew_t[c] || !sb_en, "all expected write data observed");
                check(iss_cnt[c] == done_cnt[c], "every request completed");
            end
        end
    endtask

    task clear_counters;       // fresh counters for a measured phase
        begin
            t_first_cmd = -1; t_last_cmd = -1; m_cmd_rd = 0; m_cmd_wr = 0; out_max = 0;
            max_run_be = 0; run_len = 0; last_be_cl = -1;
            for (ci = 0; ci < 5; ci = ci + 1) begin lat_rd_max[ci] = 0; lat_done_max[ci] = 0; cls_first[ci] = -1; cls_last[ci] = -1; end
        end
    endtask

    task do_reset(input integer n);
        begin
            rst_n = 1'b0;
            repeat (n) @(posedge clk);
            rst_n = 1'b1;
            repeat (4) @(posedge clk);
        end
    endtask

    // ------------------------------------------------------------------ helpers to build test scripts
    task add_seq_reads(input integer c, input integer base, input integer nreq, input integer nb, input integer gap);
        integer i;
        begin
            for (i = 0; i < nreq; i = i + 1) script_add(c, base + i * nb, nb, gap, 0, 0, 0, 0, 0);
        end
    endtask
    task add_seq_writes(input integer c, input integer base, input integer nreq, input integer nb, input integer gap,
                        input integer mode, input integer be);
        integer i;
        begin
            for (i = 0; i < nreq; i = i + 1) script_add(c, base + i * nb, nb, gap, 1, mode, 2, be, 0);
        end
    endtask

    // ================================================================== random script builders
    // Clients obey the region plan: c0/c2 read RO0/RO2, c1/c3 write W1/W3, c4 reads RO4 or W4 and writes W4.
    // In-order RAW within one client is part of the arbiter contract, so no waiting is required.
    task build_random(input integer nreq, input integer wmix, input integer gapmax);
        integer i, c, nb, ad, wr, mode, be, g;
        reg [31:0] r;
        begin
            for (i = 0; i < nreq; i = i + 1) begin
                // client 0: VFB display read, single beats, occasional 16-beat bursts of back-to-back commands
                rnd(r); g = (r[7:4] % 8 == 0) ? (r[15:8] % (gapmax * 4 + 1)) : 0;
                script_add(0, RO0 + (r[27:16] % 16384), 1, g, 0, 0, 0, 0, 0);
                // client 2: engine read, 1..8 beats (sometimes long)
                rnd(r); nb = (r[3:0] == 0) ? 20 + (r[10:8]) : 1 + (r[6:4]);
                script_add(2, RO2 + (r[26:12] % (32768 - 32)), nb, r[11:7] % (gapmax + 1), 0, 0, 0, 0, 0);
                // client 1: VFB write, single beats, mostly full beats
                rnd(r); be = (r[3:0] == 0) ? (r[6:4] % 8) : 0;
                script_add(1, W1 + (r[27:16] % WSZ), 1, r[10:7] % (gapmax + 1), 1, r[13:12] % 3, r[19:16] % 4, be, 0);
                // client 3: engine write, 1..8 beats
                rnd(r); nb = 1 + r[6:4];
                script_add(3, W3 + (r[26:16] % (WSZ - 8)), nb, r[11:7] % (gapmax + 1), 1, r[13:12] % 3, r[19:16] % 6, r[22:20] % 8, 0);
                // client 4: CPU, single beats, read/write mix, RAW without waiting
                rnd(r); wr = ((r[7:4] % 16) < wmix);
                if (wr) script_add(4, W4 + (r[27:16] % (WSZ/8)), 1, r[10:8] % (gapmax + 1), 1, r[13:12] % 3, 2, r[22:20] % 8, 0);
                else if (r[28]) script_add(4, W4 + (r[27:16] % (WSZ/8)), 1, r[10:8] % (gapmax + 1), 0, 0, 0, 0, 0);
                else script_add(4, RO4 + (r[27:16] % 16384), 1, r[10:8] % (gapmax + 1), 0, 0, 0, 0, 0);
                s_lowb[4*NS + sn[4] - 1] = r[31:28] ^ r[3:0];
                s_lowb[2*NS + sn[2] - 1] = r[9:5];
                s_lowb[3*NS + sn[3] - 1] = r[14:10];
            end
        end
    endtask

    integer span, nbeats;
    task report_throughput(input [8*24-1:0] name);
        begin
            span = t_last_cmd - t_first_cmd + 1;
            nbeats = m_cmd_rd + m_cmd_wr;
            $display("MEASURE %0s: native commands=%0d span=%0d cycles => %0d.%02d cycles/beat; request-to-last-done=%0d",
                     name, nbeats, span, (span * 100 / nbeats) / 100, (span * 100 / nbeats) % 100, t_last_done - ph_start);
        end
    endtask
    task model_ideal(input integer lat);
        begin set_model(256, 256, lat, lat, 0, 0); end
    endtask
    task model_default;
        begin set_model(200, 200, 9, 21, 1, 0); end
    endtask

    // ================================================================== test sequence
    integer i, j, c, k, lat_i, run_i;
    reg [31:0] r4;
    reg [31:0] rv;
    integer stop_after;
    task maybe_stop(input integer n);
        begin
            if (stop_after <= n) begin
                $display("TB_P10_DDRARB: %0s checks=%0d errors=%0d (stopped after T%0d)", (errors == 0) ? "PASS" : "FAIL", checks, errors, n);
                $finish;
            end
        end
    endtask
    initial begin
        if (!$value$plusargs("STOP=%d", stop_after)) stop_after = 99;
        if (!$value$plusargs("SEEDX=%d", seed_x)) seed_x = 0;
        rng = rng ^ seed_x[31:0];
        clear_all;
        #1;
        for (c = 0; c < 5; c = c + 1) begin rdata_ready[c] = 1'b1; end
        repeat (6) @(posedge clk);
        init_mem;
        rst_n = 1'b1;
        repeat (8) @(posedge clk);

        // =========== T1: one read and one write per client, default model (random ready, latency 9..21, refresh)
        $display("T1 basic single transactions");
        clear_all;
        script_add(0, RO0 + 5, 1, 0, 0, 0, 0, 0, 1);
        script_add(2, RO2 + 7, 1, 0, 0, 0, 0, 0, 1);
        script_add(4, RO4 + 9, 1, 0, 0, 0, 0, 0, 1);
        script_add(1, W1 + 3, 1, 0, 1, 0, 0, 0, 1);
        script_add(3, W3 + 4, 1, 0, 1, 0, 0, 0, 1);
        script_add(4, W4 + 5, 1, 0, 1, 0, 0, 0, 1);
        run_phase(5000, "T1");
        check_mem("T1", 0);
        check_model_clean;
        maybe_stop(1);

        // =========== T2: multi-beat requests, all three write-data timing modes, byte-enable styles, response stalls
        $display("T2 multi-beat + write data timing + byte enables");
        clear_all;
        for (i = 0; i < 24; i = i + 1) begin
            script_add(3, W3 + 8*i, 1 + (i % 8), i % 3, 1, i % 3, 1 + (i % 5), i % 3, 0);
            script_add(1, W1 + 8*i, 1 + ((i + 3) % 8), (i + 1) % 3, 1, (i + 1) % 3, 1 + ((i + 2) % 5), (i + 2) % 3, 0);
            script_add(4, W4 + 8*i, 1 + ((i + 5) % 4), (i + 2) % 4, 1, (i + 2) % 3, 3, (i + 1) % 3, 1);
            script_add(2, RO2 + 3*i, 1 + (i % 8), i % 4, 0, 0, 0, 0, 0);
            script_add(0, RO0 + 7*i, 1, i % 5, 0, 0, 0, 0, 0);
        end
        stall_pct[2] = 30; stall_pct[4] = 50; dstall_pct[1] = 20; dstall_pct[3] = 40; dstall_pct[4] = 30;
        run_phase(60000, "T2");
        check_mem("T2", 0);
        check_model_clean;
        maybe_stop(2);

        // =========== T3: byte-enable corner cases through the CPU path, read back through the CPU path
        $display("T3 byte-enable / native mask corners");
        clear_all;
        for (i = 0; i < 64; i = i + 1) begin                   // every be style on fresh beats
            script_add(4, W4 + 200 + (i % 32) * 2, 1, 0, 1, 0, 0, i % 8, 0);   // writes (same beat twice for i, i+32: merge)
            script_add(4, W4 + 200 + (i % 32) * 2, 1, 0, 0, 0, 0, 0, 0);       // read back immediately (RAW)
        end
        for (i = 0; i < 32; i = i + 1) begin                   // every single byte lane, then a full-beat read
            script_add(4, W4 + 300 + i, 1, 0, 1, 0, 0, 3, 0);
            script_add(4, W4 + 300 + i, 1, 0, 0, 0, 0, 0, 0);
        end
        run_phase(60000, "T3");
        check_mem("T3", 0);
        check_model_clean;
        maybe_stop(3);

        // =========== T4: sustained sequential throughput, always-ready IP, read latency 0 / 8 / 16
        $display("T4 sequential throughput (ready always, refresh off)");
        for (lat_i = 0; lat_i < 3; lat_i = lat_i + 1) begin
            model_ideal(lat_i * 8);
            // 4a: client 2, 256 beats as 32 requests of 8 beats
            clear_all; clear_counters;
            add_seq_reads(2, RO2 + 0, 32, 8, 0);
            run_phase(5000, "T4a");
            $display("  [read latency %0d]", lat_i * 8);
            report_throughput("c2 rd 8-beat requests");
            check((t_last_cmd - t_first_cmd + 1) <= 256 + 8, "T4a c2 sequential reads sustain ~1 beat/cycle");
            // 4b: one 255-beat request
            clear_all; clear_counters;
            script_add(2, RO2 + 1000, 255, 0, 0, 0, 0, 0, 0);
            run_phase(5000, "T4b");
            report_throughput("c2 rd one 255-beat req");
            check((t_last_cmd - t_first_cmd + 1) <= 255 + 8, "T4b c2 255-beat request sustains ~1 beat/cycle");
            // 4c: client 3 writes, 8-beat requests
            clear_all; clear_counters;
            add_seq_writes(3, W3 + 0, 32, 8, 0, 0, 0);
            run_phase(5000, "T4c");
            report_throughput("c3 wr 8-beat requests");
            check((t_last_cmd - t_first_cmd + 1) <= 256 + 8, "T4c c3 sequential writes sustain ~1 beat/cycle");
            // 4d: VFB display read: single-beat commands back to back
            clear_all; clear_counters;
            add_seq_reads(0, RO0 + 40, 128, 1, 0);
            run_phase(5000, "T4d");
            report_throughput("c0 rd single-beat cmds");
            check((t_last_cmd - t_first_cmd + 1) <= 128 + 8, "T4d c0 back-to-back reads sustain ~1 beat/cycle");
            // 4e: VFB camera write: single-beat commands back to back
            clear_all; clear_counters;
            add_seq_writes(1, W1 + 0, 128, 1, 0, 0, 0);
            run_phase(5000, "T4e");
            report_throughput("c1 wr single-beat cmds");
            check((t_last_cmd - t_first_cmd + 1) <= 128 + 8, "T4e c1 back-to-back writes sustain ~1 beat/cycle");
            // 4f: CPU single beats, pipelined requests
            clear_all; clear_counters;
            add_seq_reads(4, RO4 + 0, 64, 1, 0);
            run_phase(5000, "T4f");
            report_throughput("c4 rd single-beat reqs");
            check((t_last_cmd - t_first_cmd + 1) <= 64 + 8, "T4f c4 pipelined reads sustain ~1 beat/cycle");
            check_mem("T4", 0);
            check_model_clean;
        end

        // 4g: very long read latency: the arbiter must keep many reads in flight (route queue) and, when the
        // route queue is smaller than the latency x rate product (RQAW < 6), throttle the grants without overflow
        $display("T4g many outstanding reads (read latency 100, ready always)");
        model_ideal(100);
        clear_all; clear_counters;
        add_seq_reads(0, RO0 + 400, 192, 1, 0);
        run_phase(20000, "T4g");
        report_throughput("c0 rd 1-beat, lat 100");
        $display("MEASURE   most reads in flight at the IP = %0d (route queue %0d entries, IP model accepts at most 60)",
                 out_max, 1 << RQAW);
        check(out_max >= ((RQAW >= 6) ? 56 : (1 << RQAW) - 4), "T4g many reads kept in flight");
        check(out_max <= (1 << RQAW), "T4g reads in flight never exceed the route queue");
        check_mem("T4g", 0);
        check_model_clean;
        // the same for the response-FIFO client: credits (32 slots) bound its reads in flight
        clear_all; clear_counters;
        model_ideal(40);
        add_seq_reads(2, RO2 + 2000, 24, 8, 0);
        run_phase(20000, "T4h");
        report_throughput("c2 rd 8-beat, lat 40");
        $display("MEASURE   most reads in flight at the IP = %0d (client-2 response FIFO 32 slots)", out_max);
        check(out_max >= ((RQAW >= 6) ? 28 : (1 << RQAW) - 4), "T4h client-2 reads kept in flight");
        check_mem("T4h", 0);
        check_model_clean;

        // 4j: CPU read/write alternation with a slow IP data channel and a very short read latency.  A read and a
        // write completion of one client could only meet in the same cycle (one rsp_done pulse) if the read/write
        // fence of client 4 failed.
        $display("T4j CPU read/write alternation, slow data channel, short read latency");
        set_model(256, 60, 1, 3, 0, 0);
        clear_all; clear_counters;
        rng = 32'h0F0F_4A4A ^ seed_x[31:0];
        for (i = 0; i < 400; i = i + 1) begin
            rnd(r4);
            if (r4[8]) script_add(4, W4 + (r4[27:16] % (WSZ/8)), 1, 0, 1, r4[13:12] % 3, 2, 0, 0);
            else       script_add(4, W4 + (r4[27:16] % (WSZ/8)), 1, 0, 0, 0, 0, 0, 0);
            s_lowb[4*NS + sn[4] - 1] = r4[31:28] ^ r4[3:0];
        end
        run_phase(60000, "T4j");
        check_mem("T4j", 0);
        check_model_clean;

        // =========== T5: randomized mixed load, all clients, back-pressure on every interface, default IP model
        $display("T5 random mixed load");
        for (run_i = 0; run_i < 3; run_i = run_i + 1) begin
            rng = 32'h2545F491 + run_i * 32'h1000193 ^ seed_x[31:0];
            model_default;
            clear_all;
            build_random(300, 6 + 2*run_i, 2 + 3*run_i);
            stall_pct[2] = 20 + 25*run_i; stall_pct[4] = 40; dstall_pct[1] = 10; dstall_pct[3] = 25; dstall_pct[4] = 25;
            run_phase(400000, "T5");
            check_mem("T5", 0);
            check_model_clean;
        end

        // =========== T5b: random mixed load with a long, widely varying read latency: in-order returns arrive in
        // bursts and with gaps, so the route queue (small RQAW variants) and the response FIFOs run at their limits
        $display("T5b random mixed load, read latency 30..110+");
        for (run_i = 0; run_i < 3; run_i = run_i + 1) begin
            rng = 32'h6C078965 + run_i * 32'h0001_0DCD ^ seed_x[31:0];
            set_model(210 + 20*run_i, 220, 30, 110 + 30*run_i, 1, 0);
            clear_all;
            build_random(300, 6, 2 + run_i);
            stall_pct[2] = 15 + 30*run_i; stall_pct[4] = 30; dstall_pct[1] = 10; dstall_pct[3] = 20; dstall_pct[4] = 20;
            run_phase(1000000, "T5b");
            check_mem("T5b", 0);
            check_model_clean;
        end

        // =========== T6: RAW ordering with write data lagging the command (model modes 3 = LAG, 4 = OTHER)
        $display("T6 read-after-write ordering");
        for (k = 0; k < 3; k = k + 1) begin
            set_model(256, 256, 1, 1, 0, (k == 0) ? 0 : (k == 1) ? 3 : 4);
            clear_all;
            for (i = 0; i < 80; i = i + 1) begin
                script_add(4, W4 + 800 + (i % 8), 1, 0, 1, i % 3, 1, i % 8, 0);   // write
                script_add(4, W4 + 800 + (i % 8), 1, 0, 0, 0, 0, 0, 0);           // read right behind it, no wait
                script_add(4, W4 + 800 + ((i + 1) % 8), 1, 0, 0, 0, 0, 0, 0);     // read a beat written earlier
            end
            stall_pct[4] = 30;
            run_phase(60000, "T6");
            check_mem("T6", 0);
            check_model_clean;
        end

        // =========== T6b: cross-client RAW.  A read that is granted after a write to the same beat must
        // return the new data even while the IP has not yet taken the write data (slow data ready,
        // fast command ready, so a read command could overtake the write data in the IP).
        $display("T6b cross-client read-after-write");
        for (k = 0; k < 4; k = k + 1) begin
            set_model(256, (k == 0) ? 30 : (k == 1) ? 60 : (k == 2) ? 100 : 256, 1, 1 + 3*k, 0, 0);
            clear_all;
            sb_en = 1'b0;
            for (i = 0; i < 48; i = i + 1)       // c3 writes beat X every 71 cycles
                script_add(3, W3 + 1500 + i, 1, 70, 1, i % 3, 0, (i % 4 == 0) ? 6 : 0, 0);
            for (i = 0; i < 48; i = i + 1) begin // the reader presents 5..10 cycles behind the write
                j = 5 + (i % 6);
                if (i == 0) script_add((k % 2) ? 4 : 2, W3 + 1500 + i, 1, 70 + j, 0, 0, 0, 0, 0);
                else        script_add((k % 2) ? 4 : 2, W3 + 1500 + i, 1, 70 + j - (5 + ((i - 1) % 6)) - 1, 0, 0, 0, 0, 0);
            end
            run_phase(60000, "T6b");
            check_mem("T6b", 0);
            sb_en = 1'b1;
        end
        model_default;

        // =========== T7: IP ready skew modes (COINC / LEAD / LAG / OTHER) with write-heavy random load
        $display("T7 IP write command/data skew modes");
        for (k = 1; k <= 4; k = k + 1) begin
            rng = 32'h6C078965 + k ^ seed_x[31:0];
            set_model(256, 256, 4, 12, 1, k);
            clear_all;
            build_random(120, 12, 2);
            dstall_pct[1] = 10; dstall_pct[3] = 10; dstall_pct[4] = 10; stall_pct[2] = 20; stall_pct[4] = 20;
            run_phase(200000, "T7");
            check_mem("T7", 0);
            check_model_clean;
        end
        model_default;

        // =========== T8: priorities, fairness, isolation
        $display("T8 priorities / fairness / starvation / response isolation");
        model_ideal(16);
        // 8a: engine read c2 and write c3 both backlogged with long requests: run length <= LOCK_MAX
        clear_all; clear_counters;
        script_add(2, RO2 + 0, 200, 0, 0, 0, 0, 0, 0);
        script_add(2, RO2 + 300, 200, 0, 0, 0, 0, 0, 0);
        script_add(3, W3 + 0, 200, 0, 1, 0, 0, 0, 0);
        script_add(3, W3 + 300, 200, 0, 1, 0, 0, 0, 0);
        run_phase(20000, "T8a");
        $display("MEASURE fairness: longest run of consecutive commands of one best-effort client = %0d (LOCK_MAX=8)", max_run_be);
        check(max_run_be <= 8, "T8a best-effort burst limited to LOCK_MAX beats while both are backlogged");
        check_mem("T8a", 0);
        // 8b: CPU starvation bound under best-effort saturation + VFB duty
        clear_all; clear_counters;
        for (c = 0; c < 400; c = c + 1) script_add(2, RO2 + (c * 8) % 20000, 8, 0, 0, 0, 0, 0, 0);
        for (c = 0; c < 400; c = c + 1) script_add(3, W3 + (c * 8) % 4000, 8, 0, 1, 0, 0, 0, 0);
        for (c = 0; c < 16; c = c + 1) begin
            for (i = 0; i < 24; i = i + 1) script_add(0, RO0 + c*64 + i, 1, (i == 0) ? 150 : 0, 0, 0, 0, 0, 0);
        end
        for (c = 0; c < 40; c = c + 1) script_add(4, RO4 + 11*c, 1, 60, 0, 0, 0, 0, 1);
        run_phase(120000, "T8b");
        $display("MEASURE worst-case latency under load (request presented -> first data, cycles): c0=%0d c2=%0d c4=%0d",
                 lat_rd_max[0], lat_rd_max[2], lat_rd_max[4]);
        check(lat_rd_max[4] <= 32 + 8 + 24 + 8 + 16 + 40, "T8b CPU read latency bounded (STARVE + burst + VFB burst + IP)");
        check(lat_rd_max[0] <= 8 + 8 + 16 + 40, "T8b VFB read latency bounded (one best-effort burst + IP latency)");
        check_mem("T8b", 0);
        // 8c: consumer of client 2 stalled ~97% of the time must not disturb client 0
        clear_all; clear_counters;
        lat_rd_max[0] = 0;
        add_seq_reads(2, RO2 + 100, 120, 8, 0);
        for (i = 0; i < 64; i = i + 1) script_add(0, RO0 + 77 + i, 1, 20, 0, 0, 0, 0, 0);
        stall_pct[2] = 97;
        full2_cyc = 0;
        run_phase(200000, "T8c");
        $display("MEASURE isolation: c0 worst read latency while c2 consumer is stalled 97%% = %0d (client-2 response FIFO full for %0d cycles)",
                 lat_rd_max[0], full2_cyc);
        check(full2_cyc > 0, "T8c client-2 response FIFO reached its credit limit");
        check(lat_rd_max[0] <= 8 + 16 + 40, "T8c VFB read unaffected by a stalled best-effort consumer");
        check_model_clean;
        // 8e: the same for the CPU: its response FIFO (32 slots) fills while its consumer is stalled ~97% of the
        // time; client 0 and the (unstalled) engine read must not notice, and no read data may be lost or mixed up
        clear_all; clear_counters;
        lat_rd_max[0] = 0; full4_cyc = 0;
        add_seq_reads(4, RO4 + 1000, 120, 1, 0);
        add_seq_reads(2, RO2 + 3000, 40, 8, 0);
        for (i = 0; i < 64; i = i + 1) script_add(0, RO0 + 177 + i, 1, 20, 0, 0, 0, 0, 0);
        stall_pct[4] = 97;
        run_phase(200000, "T8e");
        $display("MEASURE isolation: c0 worst read latency while c4 consumer is stalled 97%% = %0d (client-4 response FIFO full for %0d cycles)",
                 lat_rd_max[0], full4_cyc);
        check(full4_cyc > 0, "T8e client-4 response FIFO reached its credit limit");
        check(lat_rd_max[0] <= 8 + 16 + 40, "T8e VFB read unaffected by a stalled CPU consumer");
        check_mem("T8e", 0);
        check_model_clean;
        // 8d: strict priority order c0 > c1 > best effort when all are backlogged (IP ready every cycle)
        clear_all; clear_counters;
        add_seq_reads(0, RO0 + 400, 96, 1, 0);
        add_seq_writes(1, W1 + 500, 24, 1, 0, 0, 0);
        add_seq_reads(2, RO2 + 900, 6, 8, 0);
        add_seq_writes(3, W3 + 900, 6, 8, 0, 0, 0);
        add_seq_reads(4, RO4 + 500, 12, 1, 0);
        run_phase(20000, "T8d");
        $display("MEASURE priority: first/last native command cycle per client: c0 %0d..%0d  c1 %0d..%0d  c2 %0d..%0d  c3 %0d..%0d  c4 %0d..%0d",
                 cls_first[0], cls_last[0], cls_first[1], cls_last[1], cls_first[2], cls_last[2], cls_first[3], cls_last[3], cls_first[4], cls_last[4]);
        check(cls_first[1] > cls_last[0], "T8d client 1 (VFB write) waits for client 0 (VFB read) while both are backlogged");
        check(cls_first[2] > cls_last[1] && cls_first[3] > cls_last[1] && cls_first[4] > cls_last[1],
              "T8d best-effort clients wait for both isochronous clients while they are backlogged");
        check_mem("T8d", 0);
        check_model_clean;
        model_default;

        // =========== T9: large requests, address plan boundaries
        $display("T9 255-beat requests / boundaries");
        clear_all;
        script_add(2, RO2 + 5, 255, 0, 0, 0, 0, 0, 0);
        script_add(3, W3 + 0, 255, 0, 1, 1, 3, 0, 0);
        script_add(3, W3 + 2000, 255, 0, 1, 2, 2, 2, 0);
        script_add(4, W4 + WSZ - 1, 1, 0, 1, 0, 0, 0, 0);
        script_add(4, W4 + WSZ - 1, 1, 0, 0, 0, 0, 0, 0);
        run_phase(100000, "T9");
        check_mem("T9", 0);
        check_model_clean;

        // =========== T10: reset in the middle of heavy traffic, then recovery
        $display("T10 reset mid-flight and recovery");
        for (run_i = 0; run_i < 6; run_i = run_i + 1) begin
            rng = 32'hA5A5_1234 + run_i * 7919 ^ seed_x[31:0];
            model_default;
            clear_all;
            build_random(150, 8, 2);
            stall_pct[2] = 30; stall_pct[4] = 30; dstall_pct[3] = 20;
            phase_end = 1'b0; abort = 1'b0; thr_done = 5'b00000;
            fork
                begin client_req(0); end
                begin client_req(1); end
                begin client_req(2); end
                begin client_req(3); end
                begin client_req(4); end
                begin
                    repeat (50 + 37 * run_i * run_i + 11 * run_i) @(posedge clk);
                    abort = 1'b1;                       // stop all clients where they stand
                    @(posedge clk);
                    req_valid <= 5'd0; wdata_valid <= 5'd0;
                    rst_n = 1'b0;                       // DUT and DDR model reset together
                    repeat (3 + run_i) @(posedge clk);
                    rst_n = 1'b1;
                    repeat (4) @(posedge clk);
                    phase_end = 1'b1;
                end
            join
            // keep `abort` high while the checker state is rebuilt, so no stale beat is presented
            @(posedge clk);
            check(busy === 5'd0, "T10 busy clear after reset");
            check(rdata_valid === 5'd0, "T10 no stale read data after reset");
            check(wdata_ready === 5'b11010, "T10 write staging buffers empty after reset");
            check(req_ready === 5'b11111, "T10 request slots free after reset");
            // restore memory image and reference, then prove the subsystem works again
            init_mem;
            rng = 32'h1111_2222 + run_i ^ seed_x[31:0];
            clear_all; clear_counters;
            build_random(60, 8, 2);
            run_phase(100000, "T10b");
            check_mem("T10", 0);
        end
        // after the last reset the sticky error flags must be clean (reset clears them), and the model clean
        check_mem("final-full", 1);
        check_model_clean;

        $display("TB_P10_DDRARB: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end

    initial begin
        #800_000_000;
        $display("TB_P10_DDRARB: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $finish;
    end
endmodule
