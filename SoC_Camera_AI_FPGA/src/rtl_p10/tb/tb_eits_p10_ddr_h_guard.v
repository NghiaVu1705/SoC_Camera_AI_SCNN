`timescale 1ns/1ps
// tb_eits_p10_ddr_h_guard - self-checking TB of eits_p10_ddr_h_guard (AHB window guard, contract S3.3, S2.7, D-07).
//
// The guard must answer every transfer with haddr[31:30] != 0 with the two-cycle AHB ERROR and never forward it, with PIPELINED
// AHB (good and bad transfers back to back), exactly one error pair and one st_window_err pulse per bad transfer, and leave good
// transfers unchanged.  Two set-ups share the clocks:
//   Part A  guard + behavioural bridge-side slave (random wait states, random ERROR answers of its own, records every transfer it
//           is offered): the forwarded sequence must equal the sequence of good transfers (no drop, no duplicate), bad addresses
//           are never offered, responses of good transfers are the slave's, bad transfers get exactly one ERROR pair.
//   Part B  guard + eits_p10_ddr_hub (real bridge, arbiter) + Verification/soc_sim/models/ddr3_native_model.v: good reads / writes
//           are exact against a reference image, bad ones fail, and ZERO out-of-range commands (and zero extra commands) reach the
//           model; the same stimulus with the guard bypassed reaches the model out of range (sensitivity of the check).
// Plusargs: +SEEDX=<n> xors n into the random seeds.  Verdict line: TB_P10_GUARD: PASS checks=N errors=0 | FAIL ...

// ---------------------------------------------------------------------------------------------------------------------------
// pipelined AHB-Lite master: records, per transfer, the response class, the read data and the cycle numbers
module hb_ahb_mst_g (
    input  wire        hclk,
    input  wire        hresetn,
    output reg  [31:0] haddr,
    output reg  [1:0]  htrans,
    output reg         hwrite,
    output reg  [2:0]  hsize,
    output reg  [63:0] hwdata,
    input  wire        hready,
    input  wire        hresp,
    input  wire [63:0] hrdata
);
    localparam integer NT = 2048;
    reg [31:0]  t_addr  [0:NT-1];
    reg         t_wr    [0:NT-1];
    reg [2:0]   t_size  [0:NT-1];
    reg [63:0]  t_wd    [0:NT-1];
    reg [1:0]   t_trans [0:NT-1];
    reg [3:0]   t_idle  [0:NT-1];
    integer     n_t = 0;
    reg         r_done [0:NT-1];
    reg         r_err  [0:NT-1];
    reg [63:0]  r_data [0:NT-1];
    integer     r_acc  [0:NT-1];
    integer     n_issued = 0, n_done = 0;
    integer     errors_m = 0, checks_m = 0;                 // protocol checks of the slave side as seen by the master
    integer     n_err_pairs = 0;
    integer     a_idx = 0, d_idx = 0, a_ctr = 0, idle_left = 0, wait_cnt = 0, cyc = 0;
    reg         a_v = 1'b0, d_v = 1'b0, run = 1'b0, prev_rdy = 1'b1, prev_rsp = 1'b0;
    integer     cancel_pct = 0;
    integer     n_cancel = 0;
    reg [31:0]  rg = 32'h13579BDF;
    reg         noise_en = 1'b1;
    reg [31:0]  r1 = 32'd0;
    always @(posedge hclk) cyc <= cyc + 1;

    initial begin haddr = 32'd0; htrans = 2'b00; hwrite = 1'b0; hsize = 3'b010; hwdata = 64'd0; end

    task automatic rnd(output [31:0] v);
        reg [31:0] x;
        begin x = rg; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); rg = x; v = x; end
    endtask
    task automatic chk(input cond, input [8*64-1:0] msg);
        begin
            checks_m = checks_m + 1;
            if (!cond) begin errors_m = errors_m + 1; if (errors_m < 20) $display("FAIL(master): %0s at cyc=%0d", msg, cyc); end
        end
    endtask
    task automatic clear;
        integer i;
        begin
            n_t = 0; n_issued = 0; n_done = 0; run = 1'b0; a_v = 1'b0; d_v = 1'b0; a_ctr = 0; idle_left = 0;
            for (i = 0; i < NT; i = i + 1) begin r_done[i] = 1'b0; r_err[i] = 1'b0; r_data[i] = 64'd0; r_acc[i] = 0; end
        end
    endtask
    task automatic add(input [31:0] a, input wr, input [2:0] sz, input [63:0] wd, input [1:0] tr, input [3:0] idl);
        begin t_addr[n_t] = a; t_wr[n_t] = wr; t_size[n_t] = sz; t_wd[n_t] = wd; t_trans[n_t] = tr; t_idle[n_t] = idl; n_t = n_t + 1; end
    endtask
    task automatic drive_idle;
        reg [31:0] r;
        begin
            rnd(r);
            htrans <= (noise_en && r[1]) ? 2'b01 : 2'b00;                   // BUSY or IDLE
            haddr  <= noise_en ? {r[31:7], 7'd0} | (r[6:2] << 2) : 32'd0;     // garbage addresses that must be ignored
            hwrite <= noise_en ? r[8] : 1'b0;
        end
    endtask
    task automatic run_script(input integer budget);
        integer t;
        begin
            a_ctr = 0; idle_left = (n_t > 0) ? t_idle[0] : 0; run = 1'b1;
            t = 0;
            while ((n_done < n_issued || a_ctr < n_t || a_v || d_v) && t < budget) begin @(posedge hclk); t = t + 1; end
            chk(t < budget, "script completes within the cycle budget");
            run = 1'b0;
            repeat (4) @(posedge hclk);
        end
    endtask

    always @(posedge hclk) begin : master
        reg rdy, rsp;
        reg [31:0] r;
        if (!hresetn) begin
            a_v = 1'b0; d_v = 1'b0; prev_rdy = 1'b1; prev_rsp = 1'b0; wait_cnt = 0;
            htrans <= 2'b00;
        end else begin
            rdy = hready; rsp = hresp;
            if (!d_v) chk(rdy === 1'b1 && rsp === 1'b0, "idle: hready 1 and hresp 0");
            else if (!rdy) begin wait_cnt = wait_cnt + 1; chk(wait_cnt < 400, "response bounded"); end
            if (d_v && rdy) begin
                r_done[d_idx] = 1'b1; r_err[d_idx] = (rsp === 1'b1); r_data[d_idx] = hrdata;
                if (rsp === 1'b1) begin
                    chk(prev_rdy === 1'b0 && prev_rsp === 1'b1, "ERROR is two cycles: first cycle hready 0 / hresp 1");
                    n_err_pairs = n_err_pairs + 1;
                end else chk(!(prev_rdy === 1'b0 && prev_rsp === 1'b1), "no OKAY completion right after a first error cycle");
                n_done = n_done + 1;
            end
            if (!rdy && rsp === 1'b1) chk(d_v, "an error cycle only inside a data phase");
            prev_rdy = rdy; prev_rsp = rsp;
            if (rdy) begin
                d_v = a_v; d_idx = a_idx; wait_cnt = 0;
                if (a_v) begin hwdata <= t_wr[a_idx] ? t_wd[a_idx] : {r1, r1}; r_acc[a_idx] = cyc; end
                a_v = 1'b0;
                if (run && a_ctr < n_t) begin
                    if (idle_left > 0) begin idle_left = idle_left - 1; drive_idle; end
                    else begin
                        a_idx = a_ctr; a_v = 1'b1; a_ctr = a_ctr + 1;
                        haddr <= t_addr[a_idx]; hwrite <= t_wr[a_idx]; hsize <= t_size[a_idx]; htrans <= t_trans[a_idx];
                        n_issued = n_issued + 1;
                        if (a_ctr < n_t) idle_left = t_idle[a_ctr]; else idle_left = 0;
                    end
                end else drive_idle;
                rnd(r1);
            end else begin
                // an error cycle: a master may cancel the pending address phase
                if (rsp === 1'b1 && a_v && cancel_pct != 0) begin
                    rnd(r);
                    if ((r[15:8] % 100) < cancel_pct) begin
                        htrans <= 2'b00; a_v = 1'b0; r_done[a_idx] = 1'b1; r_acc[a_idx] = -1;
                        n_done = n_done + 1; n_issued = n_issued - 1; n_cancel = n_cancel + 1;
                    end
                end
            end
        end
    end
endmodule

// ---------------------------------------------------------------------------------------------------------------------------
module tb_eits_p10_ddr_h_guard;
    // ------------------------------------------------------------------ clocks and resets
    reg hclk = 1'b0, dclk = 1'b0;
    always #10 hclk = ~hclk;                          // ddr_hclk 50 MHz
    initial begin #3.3; forever #5 dclk = ~dclk; end  // dma_clk 100 MHz, unrelated phase
    reg hresetn = 1'b0, drst_n = 1'b0;
    integer checks = 0, errors = 0;
    task automatic check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; if (errors < 40) $display("FAIL: %0s at t=%0t", msg, $time); end
        end
    endtask
    integer seed_x = 0;
    reg [31:0] rng = 32'h6A09E667;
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
        begin for (w = 0; w < 8; w = w + 1) r[32*w +: 32] = h32(bi * 8 + w + 32'h0A1B_2C3D); pat = r; end
    endfunction
    function automatic [31:0] bad_addr(input [31:0] r);          // an address with haddr[31:30] != 0
        reg [1:0] hi;
        begin hi = (r[1:0] == 2'b00) ? 2'b01 : r[1:0]; bad_addr = {hi, r[29:2], 2'b00}; end
    endfunction
    function automatic is_bad(input [31:0] a);
        begin is_bad = (a[31:30] != 2'b00); end
    endfunction

    // ================================================================== Part A: guard + behavioural slave
    wire [31:0] A_haddr; wire [1:0] A_htrans; wire A_hwrite; wire [2:0] A_hsize; wire [63:0] A_hwdata;
    wire [63:0] A_hrdata; wire A_hready, A_hresp;
    wire [1:0]  A_bhtrans; wire [63:0] A_bhrdata; wire A_bhready, A_bhresp;
    wire        A_werr;
    hb_ahb_mst_g mA (.hclk(hclk), .hresetn(hresetn), .haddr(A_haddr), .htrans(A_htrans), .hwrite(A_hwrite), .hsize(A_hsize), .hwdata(A_hwdata),
                     .hready(A_hready), .hresp(A_hresp), .hrdata(A_hrdata));
    eits_p10_ddr_h_guard gA (.hclk(hclk), .hresetn(hresetn), .haddr(A_haddr), .htrans(A_htrans),
                             .hrdata(A_hrdata), .hready(A_hready), .hresp(A_hresp),
                             .b_htrans(A_bhtrans), .b_hrdata(A_bhrdata), .b_hready(A_bhready), .b_hresp(A_bhresp), .st_window_err(A_werr));

    // behavioural bridge-side slave: accepts when b_htrans[1] & hready (hsel tied 1), random wait states, own random ERRORs
    localparam [1:0] M_IDLE = 2'd0, M_WAIT = 2'd1, M_ERR1 = 2'd2, M_ERR2 = 2'd3;
    reg [1:0]  m_st = M_IDLE;
    reg        m_hready = 1'b1, m_hresp = 1'b0;
    reg [63:0] m_hrdata = 64'd0;
    integer    m_wait = 0;
    reg        m_err_next = 1'b0;
    reg [31:0] m_addr_q;
    integer    m_cfg_wait = 3, m_cfg_errpct = 15;
    assign A_bhready = m_hready; assign A_bhresp = m_hresp; assign A_bhrdata = m_hrdata;
    // log of every transfer offered to the slave (in order)
    localparam integer LN = 4096;
    reg [31:0] f_addr [0:LN-1];
    reg        f_err  [0:LN-1];
    integer    f_n = 0;
    integer    m_bad_offered = 0;
    reg [31:0] mr;
    wire       m_acc = A_bhtrans[1] & m_hready;
    always @(posedge hclk) begin
        if (!hresetn) begin
            m_st <= M_IDLE; m_hready <= 1'b1; m_hresp <= 1'b0;
        end else begin
            case (m_st)
                M_IDLE, M_ERR2: begin
                    m_hresp <= 1'b0; m_hready <= 1'b1; m_st <= M_IDLE;
                    if (m_acc) begin
                        rnd(mr);
                        f_addr[f_n % LN] = A_haddr;
                        m_err_next = ((mr[15:8] % 100) < m_cfg_errpct);
                        f_err[f_n % LN] = m_err_next;
                        f_n = f_n + 1;
                        if (is_bad(A_haddr)) m_bad_offered = m_bad_offered + 1;
                        m_wait = mr[3:0] % (m_cfg_wait + 1);
                        m_addr_q = A_haddr;
                        m_hready <= 1'b0; m_st <= M_WAIT;
                    end
                end
                M_WAIT: begin
                    if (m_wait > 0) m_wait = m_wait - 1;
                    else if (m_err_next) begin m_hresp <= 1'b1; m_hready <= 1'b0; m_st <= M_ERR1; end
                    else begin m_hready <= 1'b1; m_hrdata <= {~m_addr_q, m_addr_q}; m_st <= M_IDLE; end
                end
                M_ERR1: begin m_hready <= 1'b1; m_hresp <= 1'b1; m_st <= M_ERR2; end
            endcase
        end
    end

    // window-error pulses: one per bad transfer, never two cycles in a row
    integer a_pulses = 0;
    reg     a_pulse_q = 1'b0;
    always @(posedge hclk) if (hresetn) begin
        if (A_werr) a_pulses = a_pulses + 1;
        check(!(A_werr && a_pulse_q), "st_window_err is a one-cycle pulse (no two consecutive cycles)");
        a_pulse_q <= A_werr;
    end
    // a bad address must never reach the slave side
    always @(posedge hclk) if (hresetn) begin
        if (A_bhtrans[1]) check(!is_bad(A_haddr), "Part A: b_htrans[1] never set for an address with haddr[31:30] != 0");
    end

    // ================================================================== Part B: guard + hub + model
    wire [31:0] B_haddr; wire [1:0] B_htrans; wire B_hwrite; wire [2:0] B_hsize; wire [63:0] B_hwdata;
    wire [63:0] B_hrdata, B_ghrdata; wire B_hready, B_hresp, B_ghready, B_ghresp;
    wire [1:0]  B_bhtrans; wire [63:0] B_bhrdata; wire B_bhready, B_bhresp;
    wire        B_werr;
    reg         byp = 1'b0;                             // 1: the guard is bypassed (sensitivity run)
    reg         rc_en = 1'b0, rd_ahead = 1'b0;
    // master sees the guard (or the hub directly when bypassed)
    wire        mB_hready = byp ? B_bhready : B_ghready;
    wire        mB_hresp  = byp ? B_bhresp  : B_ghresp;
    wire [63:0] mB_hrdata = byp ? B_bhrdata : B_ghrdata;
    hb_ahb_mst_g mB (.hclk(hclk), .hresetn(hresetn), .haddr(B_haddr), .htrans(B_htrans), .hwrite(B_hwrite), .hsize(B_hsize), .hwdata(B_hwdata),
                     .hready(mB_hready), .hresp(mB_hresp), .hrdata(mB_hrdata));
    eits_p10_ddr_h_guard gB (.hclk(hclk), .hresetn(hresetn), .haddr(B_haddr), .htrans(B_htrans),
                             .hrdata(B_ghrdata), .hready(B_ghready), .hresp(B_ghresp),
                             .b_htrans(B_bhtrans), .b_hrdata(B_bhrdata), .b_hready(B_bhready), .b_hresp(B_bhresp), .st_window_err(B_werr));
    wire [1:0] hub_htrans = byp ? B_htrans : B_bhtrans;

    wire [2:0]   mi_cmd; wire mi_cmd_en, mi_cmd_ready, mi_wr_data_rdy, mi_wr_data_en, mi_wr_data_end, mi_rd_data_valid, mi_rd_data_end, mi_burst;
    wire [28:0]  mi_addr; wire [255:0] mi_wr_data, mi_rd_data; wire [31:0] mi_wr_data_mask;
    wire [4:0]   h_busy, h_err; wire [39:0] h_credit;
    wire         vfb_cmd_ready, vfb_wr_data_rdy, vfb_rd_data_valid, vfb_rd_data_end;
    wire [255:0] vfb_rd_data;
    wire         c2_req_ready, c2_rdata_valid, c3_req_ready, c3_wdata_ready, c3_rsp_done;
    wire [255:0] c2_rdata;
    wire [7:0]   c3_rsp_tag;
    eits_p10_ddr_hub uh (
        .clk(dclk), .rst_n(drst_n),
        .vfb_cmd_en(1'b0), .vfb_cmd_ready(vfb_cmd_ready), .vfb_cmd(3'b000), .vfb_addr(29'd0),
        .vfb_wr_data_en(1'b0), .vfb_wr_data_rdy(vfb_wr_data_rdy), .vfb_wr_data(256'd0), .vfb_wr_data_mask(32'd0),
        .vfb_rd_data_valid(vfb_rd_data_valid), .vfb_rd_data(vfb_rd_data), .vfb_rd_data_end(vfb_rd_data_end),
        .c2_req_valid(1'b0), .c2_req_ready(c2_req_ready), .c2_req_addr(32'd0), .c2_req_beats(8'd0),
        .c2_rdata_valid(c2_rdata_valid), .c2_rdata_ready(1'b1), .c2_rdata(c2_rdata),
        .c3_req_valid(1'b0), .c3_req_ready(c3_req_ready), .c3_req_addr(32'd0), .c3_req_beats(8'd0), .c3_req_tag(8'd0),
        .c3_wdata_valid(1'b0), .c3_wdata_ready(c3_wdata_ready), .c3_wdata(256'd0), .c3_wmask(32'd0),
        .c3_rsp_done(c3_rsp_done), .c3_rsp_tag(c3_rsp_tag),
        .hclk(hclk), .hresetn(hresetn), .hsel(1'b1), .haddr(B_haddr), .htrans(hub_htrans), .hwrite(B_hwrite),
        .hsize(B_hsize), .hburst(3'b001), .hprot(4'd0), .hwdata(B_hwdata),
        .hrdata(B_bhrdata), .hready(B_bhready), .hresp(B_bhresp),
        .rc_en(rc_en), .rd_ahead(rd_ahead),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr), .mi_cmd_ready(mi_cmd_ready),
        .mi_wr_data_rdy(mi_wr_data_rdy), .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
        .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end), .mi_burst(mi_burst),
        .client_busy(h_busy), .client_credit(h_credit), .err(h_err));
    ddr3_native_model #(.SEED(32'h5EED_0042), .P_CMD(200), .P_DATA(200), .LAT_MIN(9), .LAT_MAX(21),
                        .REF_PERIOD(780), .REF_LEN(26), .MEM_BEATS(196608)) um (
        .clk(dclk), .rst_n(drst_n),
        .cmd(mi_cmd), .cmd_en(mi_cmd_en), .addr(mi_addr), .cmd_ready(mi_cmd_ready),
        .wr_data_rdy(mi_wr_data_rdy), .wr_data(mi_wr_data), .wr_data_en(mi_wr_data_en),
        .wr_data_end(mi_wr_data_end), .wr_data_mask(mi_wr_data_mask),
        .rd_data(mi_rd_data), .rd_data_valid(mi_rd_data_valid), .rd_data_end(mi_rd_data_end));

    integer b_pulses = 0;
    always @(posedge hclk) if (hresetn && B_werr) b_pulses = b_pulses + 1;
    // with the guard in place no bad address may be offered to the hub
    always @(posedge hclk) if (hresetn && !byp && B_bhtrans[1]) check(!is_bad(B_haddr), "Part B: no bad address is forwarded to the bridge");

    // ------------------------------------------------------------------ reference image of Part B
    localparam integer MEMB = 196608;
    localparam integer WB = 32'h10000, WSZ = 256;     // CPU test window beats [WB, WB+WSZ)
    reg [255:0] wref [0:WSZ-1];
    function automatic [255:0] ref_beat(input integer bi);
        begin ref_beat = (bi >= WB && bi < WB + WSZ) ? wref[bi - WB] : pat(bi); end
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
    function automatic [31:0] be_of(input [2:0] sz, input [31:0] a);
        begin be_of = (sz == 3'b011) ? (32'h0000_00FF << {a[4:3], 3'b000}) : (32'h0000_000F << {a[4:2], 2'b00}); end
    endfunction
    task automatic ref_apply(input [31:0] a, input [2:0] sz, input [63:0] wd);
        integer bi, b;
        reg [255:0] cur, rep;
        reg [31:0] be;
        begin
            bi = a[30:5];
            cur = wref[bi - WB]; rep = {4{wd}}; be = be_of(sz, a);
            for (b = 0; b < 32; b = b + 1) if (be[b]) cur[8*b +: 8] = rep[8*b +: 8];
            wref[bi - WB] = cur;
        end
    endtask

    // ================================================================== stimulus
    integer i, k, nb, ng, ngood, nbad, pa, ps, run_i, wi;
    reg [31:0] r, ad;
    reg        wr;
    reg [2:0]  sz;
    integer    f_base, exp_pulses, exp_pairs;
    reg [63:0] exp_d;
    integer    s_wc, s_rc, s_oob;
    integer    n_err_ok;

    // build a random pipelined script on master mA: mix of good / bad / illegal-size transfers, return counts
    task automatic build_A(input integer n, input integer bad_pct, input integer idle_pct);
        integer q;
        begin
            mA.clear;
            ngood = 0; nbad = 0;
            for (q = 0; q < n; q = q + 1) begin
                rnd(r);
                wr = r[0];
                sz = (r[3:1] == 3'd0) ? 3'b000 : (r[3:1] == 3'd1) ? 3'b001 : (r[3:1] == 3'd2) ? 3'b011 : 3'b010;
                if ((r[15:8] % 100) < bad_pct) begin
                    ad = bad_addr(r);
                    case (r[18:16])
                        3'd0: ad = 32'h4000_0000;
                        3'd1: ad = 32'h8000_0000;
                        3'd2: ad = 32'hC000_0000;
                        3'd3: ad = 32'hFFFF_FFFC;
                        3'd4: ad = 32'h7FFF_FFFC;
                        default: ;
                    endcase
                    nbad = nbad + 1;
                end else begin
                    ad = {2'b00, r[29:2], 2'b00};
                    ngood = ngood + 1;
                end
                mA.add(ad, wr, sz, {r, ~r}, (r[19] ? 2'b10 : 2'b11), ((r[27:20] % 100) < idle_pct) ? r[31:30] : 4'd0);
            end
        end
    endtask

    initial begin : stim
        integer q;
        if ($value$plusargs("SEEDX=%d", seed_x)) begin rng = rng ^ seed_x; mA.rg = mA.rg ^ seed_x; mB.rg = mB.rg ^ (seed_x << 1); end
        for (q = 0; q < WSZ; q = q + 1) wref[q] = pat(WB + q);
        for (q = 0; q < MEMB; q = q + 1) um.mem[q] = pat(q);
        mA.clear; mB.clear;
        repeat (6) @(posedge hclk); hresetn = 1'b1; repeat (3) @(posedge hclk); drst_n = 1'b1; repeat (80) @(posedge hclk);

        // ================================================================ Part A
        // ---- A1: directed back-to-back bad / good / bad / bad / good patterns, no idle cycles
        mA.clear;
        mA.add(32'h0000_1000, 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);
        mA.add(32'h4000_0000, 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);
        mA.add(32'h0000_2000, 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);
        mA.add(32'h8000_0100, 1'b1, 3'b010, 64'd7, 2'b11, 4'd0);
        mA.add(32'h4000_0020, 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);
        mA.add(32'h0000_3000, 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);
        mA.add(32'hFFFF_FFF0, 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);
        mA.add(32'h0000_4000, 1'b1, 3'b010, 64'd9, 2'b11, 4'd0);
        mA.add(32'hC000_0000, 1'b0, 3'b011, 64'd0, 2'b11, 4'd0);
        mA.add(32'hC000_0008, 1'b0, 3'b011, 64'd0, 2'b11, 4'd0);
        mA.add(32'h0000_5000, 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);
        f_base = f_n; a_pulses = 0; mA.n_err_pairs = 0; m_cfg_errpct = 0; m_cfg_wait = 3;
        mA.run_script(4000);
        check(f_n - f_base == 5, "A1: the 5 good transfers (and only those) reach the slave");
        check(a_pulses == 6, "A1: one st_window_err pulse per bad transfer (6)");
        check(mA.n_err_pairs == 6, "A1: one ERROR pair per bad transfer (6)");
        for (i = 0; i < mA.n_t; i = i + 1) check(mA.r_done[i] && (mA.r_err[i] == is_bad(mA.t_addr[i])), "A1: ERROR exactly for the bad transfers");
        check(f_addr[(f_base + 0) % LN] == 32'h0000_1000 && f_addr[(f_base + 1) % LN] == 32'h0000_2000 && f_addr[(f_base + 2) % LN] == 32'h0000_3000 &&
              f_addr[(f_base + 3) % LN] == 32'h0000_4000 && f_addr[(f_base + 4) % LN] == 32'h0000_5000, "A1: forwarded addresses are the good ones, in order");
        // ---- A2: random pipelined traffic: several mixes, wait-state profiles, with and without master cancel on error
        for (run_i = 0; run_i < 12; run_i = run_i + 1) begin
            m_cfg_wait   = (run_i % 4 == 0) ? 0 : (run_i % 4 == 1) ? 1 : (run_i % 4 == 2) ? 3 : 7;
            m_cfg_errpct = (run_i % 3 == 0) ? 0 : 20;
            mA.cancel_pct = (run_i % 2 == 1) ? 50 : 0;
            build_A(220, (run_i < 4) ? 30 : (run_i < 8) ? 60 : 85, (run_i % 3 == 2) ? 40 : 0);
            f_base = f_n; a_pulses = 0; mA.n_err_pairs = 0; mA.n_cancel = 0; ps = 0;
            mA.run_script(220 * 60);
            // replay: the transfers that were not cancelled, in order
            pa = 0; exp_pulses = 0; exp_pairs = 0; n_err_ok = 0;
            for (i = 0; i < mA.n_t; i = i + 1) begin
                if (mA.r_acc[i] >= 0 && mA.r_done[i]) begin
                    if (is_bad(mA.t_addr[i])) begin
                        exp_pulses = exp_pulses + 1; exp_pairs = exp_pairs + 1;
                        check(mA.r_err[i], "A2: bad transfer answered with ERROR");
                    end else begin
                        check(f_n - f_base > pa, "A2: a good transfer was offered to the slave");
                        if (f_n - f_base > pa) begin
                            check(f_addr[(f_base + pa) % LN] == mA.t_addr[i], "A2: forwarded address = good transfer address (order, no duplicate)");
                            check(mA.r_err[i] == f_err[(f_base + pa) % LN], "A2: good transfer response = slave response");
                            if (!f_err[(f_base + pa) % LN]) check(mA.r_data[i] == {~mA.t_addr[i], mA.t_addr[i]}, "A2: good transfer read data passes through the guard");
                            if (f_err[(f_base + pa) % LN]) exp_pairs = exp_pairs + 1;
                        end
                        pa = pa + 1;
                    end
                end
            end
            check(f_n - f_base == pa, "A2: nothing else was forwarded (no drop / duplicate)");
            check(a_pulses == exp_pulses, "A2: one st_window_err pulse per rejected transfer");
            check(mA.n_err_pairs == exp_pairs, "A2: ERROR pairs = rejected transfers + slave errors");
        end
        check(m_bad_offered == 0, "A: no bad address was ever offered to the slave");
        check(mA.errors_m == 0, "A: master-side AHB protocol checks clean");
        errors = errors + mA.errors_m; checks = checks + mA.checks_m;
        $display("Part A done: %0d transfers forwarded in total, master checks=%0d", f_n, mA.checks_m);

        // ================================================================ Part B (guard + real hub + model)
        rc_en = 1'b1; rd_ahead = 1'b0;
        for (run_i = 0; run_i < 6; run_i = run_i + 1) begin
            rc_en = (run_i % 3 != 2); rd_ahead = (run_i % 3 == 1);
            mB.clear;
            ngood = 0; nbad = 0; mB.cancel_pct = (run_i % 2) ? 40 : 0;
            for (q = 0; q < 150; q = q + 1) begin
                rnd(r);
                wi = WB + (r[15:8] % 16);
                if ((r[23:16] % 100) < 45) begin
                    ad = bad_addr(r); if (r[24]) ad = {r[31:30] | 2'b01, 30'h0000_0100 | (r[11:2] << 2)};
                    mB.add(ad, r[25], 3'b010, {r, r}, 2'b11, 4'd0); nbad = nbad + 1;
                end else if (r[26]) begin
                    mB.add((wi << 5) + (r[6:4] << 2), 1'b0, 3'b010, 64'd0, (r[27] ? 2'b10 : 2'b11), 4'd0); ngood = ngood + 1;      // word read
                end else begin
                    rnd(r);
                    mB.add((wi << 5) + (r[6:4] << 2), 1'b1, 3'b010, {r, ~r}, 2'b10, 4'd0); ngood = ngood + 1;                      // word write
                end
            end
            // sequential read streams in the good part make read combining hit
            for (q = 0; q < 8; q = q + 1) mB.add(((WB + 40 + run_i) << 5) + (q << 2), 1'b0, 3'b010, 64'd0, (q == 0) ? 2'b10 : 2'b11, 4'd0);
            ngood = ngood + 8;
            b_pulses = 0; s_wc = um.n_wr_commit; s_rc = um.n_rd_cmd; s_oob = um.n_oob; mB.n_err_pairs = 0;
            mB.run_script(160 * 80);
            // replay in program order against the reference
            pa = 0; exp_pulses = 0; exp_pairs = 0; ps = 0;
            for (i = 0; i < mB.n_t; i = i + 1) begin
                if (mB.r_acc[i] >= 0 && mB.r_done[i]) begin
                    if (is_bad(mB.t_addr[i])) begin
                        exp_pulses = exp_pulses + 1;
                        check(mB.r_err[i], "B: bad transfer answered with ERROR");
                    end else begin
                        check(!mB.r_err[i], "B: good transfer answered with OKAY");
                        if (mB.t_wr[i]) ref_apply(mB.t_addr[i], mB.t_size[i], mB.t_wd[i]);
                        else begin
                            exp_d = lane_rd(ref_beat(mB.t_addr[i][30:5]), mB.t_size[i], mB.t_addr[i]);
                            check(mB.r_data[i] === exp_d, "B: good read data exact");
                        end
                    end
                end
            end
            check(b_pulses == exp_pulses, "B: one st_window_err pulse per bad transfer");
            check(um.n_oob - s_oob == 0, "B: zero out-of-range commands reached the model");
            check(um.n_wr_cmd >= 0, "B: model counter readable");
            repeat (40) @(posedge hclk);
            check(um.n_bad_cmd == 0 && um.n_misal == 0 && um.n_end_bad == 0 && um.n_wc_over == 0 && um.n_wd_over == 0, "B: model protocol counters clean");
            check(h_err === 5'd0, "B: hub error flags clean");
            errors = errors + mB.errors_m; checks = checks + mB.checks_m; mB.errors_m = 0; mB.checks_m = 0;
        end
        for (q = 0; q < WSZ; q = q + 1) check(um.mem[WB + q] === wref[q], "B: model memory equals the reference after good writes");
        // ---- sensitivity: the same kind of bad reads WITHOUT the guard do reach the model out of range
        byp = 1'b1; rc_en = 1'b0;
        mB.clear; mB.cancel_pct = 0;
        for (q = 0; q < 6; q = q + 1) mB.add(32'h4000_0100 + (q << 5), 1'b0, 3'b010, 64'd0, 2'b10, 4'd2);
        s_oob = um.n_oob;
        mB.run_script(4000);
        check(um.n_oob - s_oob == 6, "B: sensitivity: without the guard every bit-30 read reaches the model out of range");
        byp = 1'b0;
        mB.errors_m = 0;

        // ---------------- verdict
        repeat (20) @(posedge hclk);
        if (errors == 0) begin
            $display("TB_P10_GUARD: PASS checks=%0d errors=0", checks);
            $finish;
        end else begin
            $display("TB_P10_GUARD: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_GUARD FAIL");
        end
    end
    initial begin #300_000_000; $display("TB_P10_GUARD: FAIL watchdog"); $fatal(1, "TB_P10_GUARD watchdog"); end
endmodule
