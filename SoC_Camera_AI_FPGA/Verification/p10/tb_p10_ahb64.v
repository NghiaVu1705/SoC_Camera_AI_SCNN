// Independent AHB64 CPU-window and CDC testbench (DV-owned) - Verification Plan VM-02c, lane V2.
//
// Written from Spec v2.4 sec 7.4 T-02 and App. D.6, CR-P0-12, RTL Plan P8-03c, INTERFACE.md sections 4.5-4.8
// (behavioural contract only), the AMBA AHB-Lite protocol rules and the executable standard
// Verification/soc_sim/models/ddr3_native_model.v / vfb_behav_model.v (both unmodified).  Only the port lists of
// the DUT files were read, never their bodies.
//
// DUT   : eits_p10_ddr_subsys, CPU window (AHB-Lite 64 bit slave on hclk/hresetn, client 4 of the arbiter on clk/rst_n)
// DDR   : ddr3_native_model (unmodified; hooks stall_all / drop_reads / mode / lat_* / p_cmd / p_data are driven by this TB)
// Checkers (all black box, on the pins):
//   BFM     protocol-correct AHB-Lite master (pipelined, SINGLE/INCR/WRAP bursts, IDLE/BUSY, error policies, hsel=0 slots)
//   AHB mon slave-side AHB-Lite protocol monitor: HREADY/HRESP rules, two-cycle ERROR, no response without request,
//           master address/control/hwdata stability while HREADY is low, X checks, wait-state bound
//   SB      scoreboard: byte-accurate shadow of the 6 MiB DDR window; every read is compared lane by lane, every write
//           updates the shadow, the model memory is audited against the shadow
//   OBS     native-UI observer on the DDR pins: command code/alignment/burst, write data/mask byte accuracy against a
//           queue of expected native beats derived from the AHB transfers, stale replay / phantom command detection
//   A8      black-box fault-injection shims (+INJ=<n>) between master and DUT, between DUT outputs and master and between
//           DUT and the DDR model (transparent when INJ=0)
//
// Scenario groups (+GRP bit mask, default 0x7F):  bit0 A1 basic (lanes, byte enables, all HBURST/HTRANS, IDLE/BUSY, zero idle,
//   RAW coherence, hsel=0 slots, address map)   bit1 A2 errors (byte/halfword/larger/misaligned -> two-cycle ERROR, both master error
//   policies, no DDR access)   bit2 A3 timeout (stall_all / drop_reads hooks of the model, fail-fast, recovery, boundary sweep,
//   long idle)   bit3 A4 clock sweep inside one run (12 period/phase combinations switched at run time; the runner adds ten
//   variants, unrelated ratios and drift as plusargs)   bit4 A5 resets (hresetn, rst_n, both, every phase, DDR mid-flight, double
//   reset)   bit5 A6 contention (VFB model streaming at the real rates + DMA channels saturating clients 2/3 + CPU)   bit6 A7 CDC
//   volume (+NXFER transfers)   A8 sensitivity = runner --mutants mode (+INJ=<n>, 37 injections).
// Plusargs: +HPER=<ps> +CPER=<ps> +HPH=<ps> +CPH=<ps> (clock periods / phase offsets)  +DRIFT_H=<ps step> +DRIFT_C=<ps step>
//   +DRIFT_EVERY=<hclk cycles>  +SEED=<n> +SCALE=<percent of random counts> +NXFER=<n> +A6US=<us> +INJ=<n> +STOPFAIL +VERBOSE
//   +LATMIN +LATMAX +PCMD +PDATA (model knobs, 0 = model default)  +MAXMS=<simulated ms watchdog>
//   debug: +A5ONE +A5K= +A5D= +A5E= +A5Y= +A5W= +A5S= (one reset case; +A5STREAM / +A5DDRERR) +TRACE (cycle trace of the case)
// Simulators: Icarus 13 and Verilator 5 (--binary --timing) give the same verdict and check counts for the same plusargs; the X
//   checks (AHB.hready_hresp_known, OBS.mi_ctl_known, DUT.status_known) are only meaningful in Icarus (Verilator is two-state).
// Verdict line:  TB_P10_AHB64: PASS checks=N errors=0   /   TB_P10_AHB64: FAIL checks=N errors=E first=<check>
//
// Requirement -> check table (check names appear in every failure line and in the final per-check table):
//   T-02 CPU->DDR path, native commands      OBS.cmd_matches_ahb OBS.cmd_code_000_001 OBS.addr_beat_aligned OBS.mi_burst_high
//   CR-P0-12 mask 1 = masked, byte enables   OBS.wmask_exact_bytes OBS.wdata_lane_data SB.ddr_memory_vs_shadow
//   32-bit read lane hrdata[63:32]@haddr[2]  SB.read_data A1.lane_* SB.read_other_lane_zero
//   byte/halfword/larger/misaligned -> ERROR SB.illegal_gets_error A2.* OBS.no_unexpected_cmd (no DDR access)
//   AHB-Lite protocol (2-cycle ERROR ...)    AHB.* BFM.*
//   timeout 1024 hclk, fail-fast, recovery   A3.*
//   reset behaviour (no stale replay/resp)   A5.* OBS.no_unexpected_cmd SB.read_data
//   contention / starvation                  A6.*
//   CDC hygiene                              SB.read_data / OBS.wdata_lane_data at many phases and ratios (A7, A4)
`timescale 1ps/1ps
module tb_p10_ahb64;
    // ------------------------------------------------------------------ constants taken from the contract
    localparam integer WINB    = 196608;                 // beats of the model window (6 MiB, ddr3_native_model default)
    localparam integer TMO_H   = 1024;                   // INTERFACE.md 4.7: TIMEOUT in hclk cycles
    localparam integer STARVE  = 32;                     // INTERFACE.md 4.5: client 4 boost after STARVE waiting cycles
    localparam integer LOCKMAX = 8;                      // INTERFACE.md 4.5: burst lock of clients 2/3
    localparam integer SKEW    = 200;                    // ps between a clock edge and a TB output change
    localparam [63:0]  FOREVER = 64'hFFFF_FFFF_FFFF_FFFF;

    // ------------------------------------------------------------------ check identifiers (name table below)
    localparam integer NCHK = 96;
    localparam integer C_AHB_KNOWN  = 0,  C_AHB_IDLE   = 1,  C_AHB_ERR1   = 2,  C_AHB_ERR2   = 3,  C_AHB_BOUND  = 4,
                       C_AHB_RDKN   = 5,  C_M_HOLD     = 6,  C_M_WDHOLD   = 7,
                       C_SB_ILL     = 8,  C_SB_UNEXP   = 9,  C_SB_RD      = 10, C_SB_RDOTH   = 11, C_SB_AUDIT   = 12,
                       C_SB_UNC     = 13,
                       C_OBS_KN     = 15, C_OBS_CODE   = 16, C_OBS_ALIGN  = 17, C_OBS_BURST  = 18, C_OBS_END    = 19,
                       C_OBS_CSTAB  = 20, C_OBS_WSTAB  = 21, C_OBS_CMD    = 22, C_OBS_MASK   = 23, C_OBS_WDATA  = 24,
                       C_OBS_UNXC   = 25, C_OBS_UNXD   = 26, C_OBS_DRAIN  = 27, C_OBS_CNT    = 28,
                       C_DUT_ERR    = 29, C_DUT_KN     = 30,
                       C_A1_LHI     = 31, C_A1_LLO     = 32, C_A1_LDW     = 33, C_A1_BE      = 34, C_A1_RAW     = 35,
                       C_A1_FOR     = 36, C_A1_MAP     = 37, C_A1_ALIAS   = 38, C_A1_BURST   = 39, C_A1_MODE    = 40,
                       C_A2_NODDR   = 41, C_A2_NEXT    = 42, C_A2_ERR     = 43, C_A2_BURST   = 44,
                       C_A3_TMO     = 45, C_A3_LAT     = 46, C_A3_NOPRE   = 47, C_A3_FAST    = 48, C_A3_REC     = 49,
                       C_A3_STALE   = 50, C_A3_DROP    = 52, C_A3_NOREPL  = 53,
                       C_A5_REC     = 54, C_A5_STALE   = 55, C_A5_ERRDDR  = 57, C_A5_USE     = 58,
                       C_A5_QUIET   = 59,
                       C_A6_NOST    = 60, C_A6_LAT     = 61, C_A6_VFB     = 62, C_A6_PROG    = 63,
                       C_A7_COUNT   = 64, C_A7_PHASE   = 65,
                       C_TB_DONE    = 66, C_TB_HANG    = 67;
    integer chk_pass [0:NCHK-1];
    integer chk_fail [0:NCHK-1];
    reg [8*28-1:0] cname [0:NCHK-1];
    integer n_checks, n_errors, first_fail, cur_grp;
    integer g_chk [0:15];
    integer g_err [0:15];
    reg [8*16-1:0] gname [0:15];
    integer maxprint;

    // ------------------------------------------------------------------ configuration (plusargs)
    integer cfg_hper, cfg_cper, cfg_hph, cfg_cph, cfg_seed, cfg_scale, cfg_inj, cfg_grp, cfg_nxfer, cfg_maxms;
    integer cfg_dh, cfg_dc, cfg_dev, cfg_latmin, cfg_latmax, cfg_pcmd, cfg_pdata;
    integer cfg_verbose, cfg_stopfail;
    reg     cfg_done;

    // ------------------------------------------------------------------ clocks
    reg  hclk, clk;
    integer hper, cper;                                  // current periods (ps), changed by the drift thread
    time    t_clk_edge, t_hclk_edge;
    integer hcyc, ccyc;
    initial begin hclk = 1'b0; clk = 1'b0; hper = 20000; cper = 10000; hcyc = 0; ccyc = 0; end
    initial begin wait (cfg_done); hper = cfg_hper; #(cfg_hph); forever #(hper/2) hclk = ~hclk; end
    initial begin wait (cfg_done); cper = cfg_cper; #(cfg_cph); forever #(cper/2) clk  = ~clk;  end
    always @(posedge clk)  begin t_clk_edge  = $time; ccyc = ccyc + 1; end
    always @(posedge hclk) begin t_hclk_edge = $time; hcyc = hcyc + 1; end
    // slow ratio drift: the periods move in small steps (triangle wave inside +-8 percent of the nominal value)
    integer dh_dir, dc_dir;
    initial begin
        wait (cfg_done);
        dh_dir = 1; dc_dir = 1;
        if (cfg_dev > 0) forever begin
            repeat (cfg_dev) @(posedge hclk);
            if (cfg_dh != 0) begin
                hper = hper + 2 * dh_dir * cfg_dh;
                if (hper > cfg_hper + cfg_hper / 12) dh_dir = -1;
                if (hper < cfg_hper - cfg_hper / 12) dh_dir =  1;
            end
            if (cfg_dc != 0) begin
                cper = cper + 2 * dc_dir * cfg_dc;
                if (cper > cfg_cper + cfg_cper / 12) dc_dir = -1;
                if (cper < cfg_cper - cfg_cper / 12) dc_dir =  1;
            end
        end
    end

    task automatic hcy(input integer n);  begin repeat (n) @(posedge hclk); end endtask
    task automatic ccy(input integer n);  begin repeat (n) @(posedge clk);  end endtask

    // ------------------------------------------------------------------ pseudo random generator (xorshift32, simulator independent)
    reg [31:0] rs;
    function [31:0] rnd(input integer dummy);
        reg [31:0] t;
        begin
            t = rs; t = t ^ (t << 13); t = t ^ (t >> 17); t = t ^ (t << 5); rs = t; rnd = t;
        end
    endfunction
    function integer rr(input integer n);                // 0 .. n-1
        reg [31:0] t;
        begin t = rnd(0); rr = (n <= 1) ? 0 : (t[30:0] % n); end
    endfunction
    function integer scl(input integer n);               // scaled count
        integer v;
        begin v = (n * cfg_scale) / 100; scl = (v < 1) ? 1 : v; end
    endfunction

    // ------------------------------------------------------------------ resets (master view); the DUT sees them through the A8 shims
    reg hresetn_m, rst_n_m;
    initial begin hresetn_m = 1'b0; rst_n_m = 1'b0; end
    task automatic hrst_set(input v);  begin @(posedge hclk); #(SKEW); hresetn_m = v; end endtask
    task automatic drst_set(input v);  begin @(posedge clk);  #(SKEW); rst_n_m  = v; end endtask

    // ------------------------------------------------------------------ fault injection ids (A8, +INJ=<n>; 0 = transparent)
    localparam integer I_HSIZE = 1,  I_WDLANE = 2,  I_HA2 = 3,     I_HABIT = 4,   I_HWR = 5,      I_HRST_LOSE = 6,  I_HRST_GL = 7,
                       I_BUSY  = 8,  I_HSEL = 9,    I_RDLANE = 10, I_RESP0 = 11,  I_RDBIT = 12,   I_HANG = 13,      I_ERR1CYC = 14,
                       I_IDLEW = 15, I_MASKINV = 16, I_CMDSWAP = 17, I_ADDRSHL = 18, I_RDDROP = 19, I_RDDUP = 20,    I_RDEARLY = 21,
                       I_CRDYLOW = 22, I_RDBITM = 23, I_WDBIT = 24, I_MASKSH = 25, I_RST_LOSE = 26, I_RST_GL = 27,   I_WDLATE = 28,
                       I_ADDRBIT = 29, I_HRDYX = 30, I_RDHI0 = 31, I_CSTAB = 32, I_WSTAB = 33, I_DUPCMD = 34, I_WDBITPH = 35, I_REPLAY = 36, I_STALEHR = 37, I_REPLAYH = 38,
                       I_ERR2OKAY = 39, I_RDX = 40, I_BFMHOLD = 41, I_BFMWD = 42, I_RDLANEDUP = 43, I_MEMFLIP = 44, I_MIX = 45, I_CMDCODE = 46, I_ADDRMISAL = 47,
                       I_BURST0 = 48, I_WENDOFF = 49, I_EXTRAWD = 50, I_DROPXFER = 51, I_ERRX = 52, I_BIT31 = 53, I_ERRNEXT = 54, I_EARLYTMO = 55,
                       I_SLOWERR = 56, I_STALETMO = 57, I_SLOWRESP = 58, I_VFBDUP = 59, I_DMA0 = 60, I_STARVE = 61;
    reg inj_active;                                      // set after the initial reset: shims act only afterwards
    wire sh_mask;                                        // response shaper (declared early)
    wire         vfb_rd_data_valid, vfb_rd_data_end;     // DUT outputs used by the shims (declared early)
    wire [4:0]   dut_err;
    reg mon_dp_v, mon_ep2, mon_dp_wr, mon_dp_w32, mon_dp_a2;   // monitor state used by shims (declared early)
    integer mon_dp_wait;
    initial begin inj_active = 1'b0; mon_dp_v = 1'b0; mon_ep2 = 1'b0; mon_dp_wr = 1'b0; mon_dp_w32 = 1'b0; mon_dp_a2 = 1'b0; mon_dp_wait = 0; end

    // ------------------------------------------------------------------ AHB master side (driven by the BFM)
    reg         m_hsel, m_hwrite;
    reg  [31:0] m_haddr;
    reg  [1:0]  m_htrans;
    reg  [2:0]  m_hsize, m_hburst;
    reg  [3:0]  m_hprot;
    reg  [63:0] m_hwdata;
    wire [63:0] m_hrdata;
    wire        m_hready, m_hresp;
    initial begin m_hsel = 1'b0; m_hwrite = 1'b0; m_haddr = 32'd0; m_htrans = 2'b00; m_hsize = 3'd2; m_hburst = 3'd0; m_hprot = 4'd0; m_hwdata = 64'd0; end

    // ------------------------------------------------------------------ DUT side of the AHB shim
    wire        hresetn_d, rst_n_d;
    wire        d_hsel, d_hwrite;
    wire [31:0] d_haddr;
    wire [1:0]  d_htrans;
    wire [2:0]  d_hsize, d_hburst;
    wire [3:0]  d_hprot;
    wire [63:0] d_hwdata;
    wire [63:0] u_hrdata;
    wire        u_hready, u_hresp;

    // shim state
    reg [15:0]  lfsr;
    reg         hgl, cgl;
    integer     inj_xcnt;                                // accepted selected transfers (master view)
    reg [63:0]  hwdata_q;
    reg         hang_q;
    reg [3:0]   ph_bin;                                  // phase of the hclk edge inside the clk period (16 bins)
    wire        sel_x  = m_hsel && m_htrans[1];
    wire        inj_hw = (cfg_inj == I_HWR)  && inj_active && sel_x && (inj_xcnt % 7 == 6);
    assign hresetn_d = (cfg_inj == I_HRST_LOSE && inj_active) ? 1'b1 : (hresetn_m & ~hgl);
    assign rst_n_d   = (cfg_inj == I_RST_LOSE  && inj_active) ? 1'b1 : (rst_n_m & ~cgl);
    assign d_hsel    = (cfg_inj == I_HSEL && inj_active) ? (m_hsel | m_htrans[1]) : m_hsel;
    assign d_haddr   = (cfg_inj == I_HA2   && inj_active) ? {m_haddr[31:3], 1'b0, m_haddr[1:0]} :
                       (cfg_inj == I_HABIT && inj_active) ? {m_haddr[31:15], ~m_haddr[14], m_haddr[13:0]} :
                       (cfg_inj == I_BIT31 && inj_active) ? {1'b0, m_haddr[31] | m_haddr[30], m_haddr[29:0]} : m_haddr;
    assign d_htrans  = sh_mask ? 2'b00 :
                       (cfg_inj == I_ERRNEXT && inj_active && mon_ep2) ? 2'b00 :
                       (cfg_inj == I_DROPXFER && inj_active && sel_x && m_hwrite && (inj_xcnt % 11 == 5)) ? 2'b00 :
                       (cfg_inj == I_BUSY && inj_active && m_htrans == 2'b01) ? 2'b10 : m_htrans;
    assign d_hwrite  = m_hwrite ^ inj_hw;
    assign d_hsize   = (cfg_inj == I_HSIZE && inj_active) ? 3'd2 : m_hsize;
    assign d_hburst  = m_hburst;
    assign d_hprot   = m_hprot;
    assign d_hwdata  = (cfg_inj == I_WDLANE && inj_active) ? {m_hwdata[31:0], m_hwdata[63:32]} :
                       (cfg_inj == I_WDLATE && inj_active) ? hwdata_q : m_hwdata;

    // response shaper: SLOWERR (ERROR response 60 cycles late), SLOWRESP (OKAY response 120 cycles late), EARLYTMO (spurious ERROR after 300 wait states)
    reg [2:0]   sh_mode; integer sh_cnt; reg [63:0] sh_rd; reg sh_okay;
    wire        sh_en   = ((cfg_inj == I_SLOWERR) || (cfg_inj == I_SLOWRESP) || (cfg_inj == I_EARLYTMO)) && inj_active;
    wire        trig_e1 = sh_en && sh_mode == 3'd0 && cfg_inj == I_SLOWERR  && u_hresp === 1'b1 && u_hready === 1'b0;
    wire        trig_rs = sh_en && sh_mode == 3'd0 && cfg_inj == I_SLOWRESP && mon_dp_v && !mon_ep2 && u_hready === 1'b1 && u_hresp !== 1'b1;
    wire        trig_er = sh_en && sh_mode == 3'd0 && cfg_inj == I_EARLYTMO && mon_dp_v && !mon_ep2 && mon_dp_wait == 300 && u_hready !== 1'b1;
    wire        sh_hold = sh_en && (sh_mode == 3'd1 || trig_e1 || trig_rs);
    wire        sh_err1 = sh_en && (sh_mode == 3'd2 || trig_er);
    wire        sh_err2 = sh_en && sh_mode == 3'd3;
    wire        sh_ok4  = sh_en && sh_mode == 3'd4;
    assign      sh_mask = sh_en && (sh_mode == 3'd1 || sh_mode == 3'd2 || trig_e1 || trig_rs);
    always @(posedge hclk) begin
        if (!hresetn_m || !sh_en) begin sh_mode <= 3'd0; sh_cnt <= 0; sh_okay <= 1'b0; end
        else case (sh_mode)
            3'd0: begin
                if (trig_e1) begin sh_mode <= 3'd1; sh_cnt <= 60; sh_okay <= 1'b0; end
                else if (trig_rs) begin sh_mode <= 3'd1; sh_cnt <= 120; sh_okay <= 1'b1; sh_rd <= u_hrdata; end
                else if (trig_er) sh_mode <= 3'd3;
            end
            3'd1: begin if (sh_cnt > 1) sh_cnt <= sh_cnt - 1; else sh_mode <= sh_okay ? 3'd4 : 3'd2; end
            3'd2: sh_mode <= 3'd3;
            default: sh_mode <= 3'd0;
        endcase
    end
    initial begin sh_mode = 3'd0; sh_cnt = 0; sh_rd = 64'd0; sh_okay = 1'b0; end
    wire        idle_glitch = (cfg_inj == I_IDLEW) && inj_active && !mon_dp_v && !mon_ep2 && (lfsr[5:0] == 6'd0) && hresetn_m;
    assign m_hready = sh_hold ? 1'b0 : sh_err1 ? 1'b0 : sh_err2 ? 1'b1 : sh_ok4 ? 1'b1 :
                      (cfg_inj == I_ERR1CYC && inj_active) ? (u_hready | u_hresp) :
                      (cfg_inj == I_HANG && inj_active && hang_q) ? 1'b0 :
                      (cfg_inj == I_HRDYX && inj_active && !mon_dp_v && (lfsr[7:0] == 8'd0)) ? 1'bx :
                      (u_hready & ~idle_glitch);
    assign m_hresp   = sh_hold ? 1'b0 : sh_err1 ? 1'b1 : sh_err2 ? 1'b1 : sh_ok4 ? 1'b0 :
                       (cfg_inj == I_RESP0 && inj_active) ? 1'b0 :
                       (cfg_inj == I_ERR2OKAY && inj_active && mon_ep2) ? 1'b0 :
                       (cfg_inj == I_HANG && inj_active && hang_q) ? 1'b0 : u_hresp;
    reg [63:0] stale_val; reg stale_first, hrst_prev;
    wire stale_now = ((cfg_inj == I_STALEHR) || (cfg_inj == I_STALETMO)) && inj_active && stale_first && mon_dp_v && !mon_dp_wr && u_hready && !u_hresp;
    assign m_hrdata  = sh_ok4 ? sh_rd : stale_now ? stale_val :
                       (cfg_inj == I_RDX && inj_active && mon_dp_v && !mon_dp_wr && u_hready === 1'b1 && lfsr[3:0] == 4'd0) ? {32'hxxxx_xxxx, u_hrdata[31:0]} :
                       (cfg_inj == I_RDLANEDUP && inj_active && mon_dp_v && !mon_dp_wr && mon_dp_w32 && !mon_dp_a2) ? {u_hrdata[31:0], u_hrdata[31:0]} :
                       (cfg_inj == I_RDLANE && inj_active) ? {u_hrdata[31:0], u_hrdata[63:32]} :
                       (cfg_inj == I_RDBIT  && inj_active && ph_bin == 4'd5) ? (u_hrdata ^ 64'h0000_0000_0002_0000) :
                       (cfg_inj == I_RDHI0  && inj_active) ? {32'd0, u_hrdata[31:0]} : u_hrdata;

    always @(posedge hclk) begin
        if (lfsr == 16'd0) lfsr <= 16'hACE1;
        else lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
        hwdata_q <= m_hwdata;
        hgl <= (cfg_inj == I_HRST_GL) && inj_active && hresetn_m && (lfsr[8:0] == 9'd37);
        ph_bin <= (($time - t_clk_edge) * 16) / cper;
        if (m_hready === 1'b1 && sel_x && hresetn_m) begin
            inj_xcnt <= inj_xcnt + 1;
            if (inj_xcnt >= 40) hang_q <= 1'b1;
        end
        if (!hresetn_m) hang_q <= 1'b0;
        hrst_prev <= hresetn_m;
        if (hresetn_m && !hrst_prev && cfg_inj == I_STALEHR) stale_first <= 1'b1;
        if (cfg_inj == I_STALETMO && inj_active && mon_ep2 && mon_dp_wait >= 800) stale_first <= 1'b1;
        if (m_hready === 1'b1 && mon_dp_v && !mon_dp_wr && u_hresp !== 1'b1) begin
            if (stale_now) stale_first <= 1'b0; else stale_val <= u_hrdata;
        end
    end
    always @(posedge clk) begin
        cgl <= (cfg_inj == I_RST_GL) && inj_active && rst_n_m && (lfsr[9:0] == 10'd77);
    end
    initial begin stale_val = 64'd0; stale_first = 1'b0; hrst_prev = 1'b0; lfsr = 16'hACE1; hgl = 1'b0; cgl = 1'b0; inj_xcnt = 0; hwdata_q = 64'd0; hang_q = 1'b0; ph_bin = 4'd0; end

    // ------------------------------------------------------------------ DUT native side and the model-side shim
    wire [2:0]   mi_cmd;
    wire         mi_cmd_en, mi_wr_data_en, mi_wr_data_end, mi_burst;
    wire [28:0]  mi_addr;
    wire [255:0] mi_wr_data;
    wire [31:0]  mi_wr_data_mask;
    wire         y_cmd_ready, y_wr_data_rdy, y_rd_data_valid, y_rd_data_end;
    wire [255:0] y_rd_data;
    // what the model sees (x_*) and what the model drives (n_*)
    wire [2:0]   x_cmd;
    wire         x_cmd_en, x_wr_data_en, x_wr_data_end;
    wire [28:0]  x_addr;
    wire [255:0] x_wr_data;
    wire [31:0]  x_wr_data_mask;
    wire         n_cmd_ready, n_wr_data_rdy, n_rd_data_valid, n_rd_data_end;
    wire [255:0] n_rd_data;

    integer ncmd_acc, nrd_ret, stall_c, stall_d;
    reg     blocked_q, dup_q, early_q, early_done, dupc_q;
    reg [2:0]  cmd_prev; reg [28:0] addr_prev;
    reg [255:0] early_data;
    wire    cmd_acc_x = x_cmd_en && n_cmd_ready;
    reg     xd_q, memflip_done, vfb_dup_q; reg [255:0] xd_data; integer vfb_nrd;
    wire    xd_on = (cfg_inj == I_EXTRAWD) && inj_active && xd_q && !mi_wr_data_en;
    wire    x_burst = (cfg_inj == I_BURST0 && inj_active) ? 1'b0 : mi_burst;
    wire    starve_c = (cfg_inj == I_STARVE) && inj_active && mi_cmd == 3'b001 && mi_addr[28:3] >= 26'd57600 && mi_addr[28:3] < 26'd65536;   // CPU read commands of the A6 region never reach the DDR
    wire [4:0] s_err  = (cfg_inj == I_ERRX && inj_active && lfsr[5:0] == 6'd0) ? 5'bxxxxx : dut_err;
    function [31:0] first_en_bit(input [31:0] m);        // mask bit = 1 means not written: byte of the first written lane
        integer b;
        begin first_en_bit = 32'd0; for (b = 31; b >= 0; b = b - 1) if (!m[b]) first_en_bit = b; end
    endfunction
    wire [255:0] wd_flip = (256'd1 << (8 * first_en_bit(mi_wr_data_mask) + 3));
    reg [28:0] lw_addr; reg [255:0] lw_data; reg [31:0] lw_mask; reg lw_v, rp_arm, rp_c, rp_d, rst_prev; integer rp_delay;
    wire rp_any     = (cfg_inj == I_REPLAY) || (cfg_inj == I_REPLAYH);
    wire rp_cmd_on  = rp_any && inj_active && rp_c && !mi_cmd_en;
    wire rp_data_on = rp_any && inj_active && rp_d && !mi_wr_data_en;
    reg  hrst_prev_c;
    wire dup_on = (cfg_inj == I_DUPCMD) && inj_active && dupc_q && !mi_cmd_en;
    assign x_cmd          = rp_cmd_on ? 3'b000 : dup_on ? cmd_prev : ((cfg_inj == I_CMDSWAP && inj_active) ? {mi_cmd[2:1], ~mi_cmd[0]} :
                            (cfg_inj == I_CMDCODE && inj_active && (ncmd_acc % 7 == 3)) ? {mi_cmd[2], 1'b1, mi_cmd[0]} : mi_cmd);
    assign x_cmd_en       = (mi_cmd_en & ~(cfg_inj == I_CRDYLOW && inj_active && blocked_q) & ~starve_c) | dup_on | rp_cmd_on;
    assign x_addr         = rp_cmd_on ? lw_addr : dup_on ? addr_prev :
                            (cfg_inj == I_ADDRSHL && inj_active) ? {mi_addr[27:0], 1'b0} :
                            (cfg_inj == I_ADDRBIT && inj_active) ? {mi_addr[28:6], ~mi_addr[5], mi_addr[4:0]} :
                            (cfg_inj == I_CSTAB && inj_active && stall_c >= 2) ? {mi_addr[28:5], ~mi_addr[4], mi_addr[3:0]} :
                            (cfg_inj == I_ADDRMISAL && inj_active && (ncmd_acc % 7 == 3)) ? (mi_addr | 29'd2) : mi_addr;
    assign x_wr_data      = xd_on ? xd_data : rp_data_on ? lw_data : (cfg_inj == I_WDBIT && inj_active) ? (mi_wr_data ^ wd_flip) :
                            (cfg_inj == I_WSTAB && inj_active && stall_d >= 2) ? (mi_wr_data ^ wd_flip) :
                            (cfg_inj == I_WDBITPH && inj_active && ph_bin == 4'd5) ? (mi_wr_data ^ wd_flip) : mi_wr_data;
    assign x_wr_data_en   = (mi_wr_data_en & ~(cfg_inj == I_CRDYLOW && inj_active && blocked_q)) | rp_data_on | xd_on;
    assign x_wr_data_end  = (rp_data_on || xd_on) ? 1'b1 : (cfg_inj == I_WENDOFF && inj_active) ? 1'b0 :
                            (cfg_inj == I_MIX && inj_active && !mi_wr_data_en && lfsr[4:0] == 5'd0) ? 1'bx : mi_wr_data_end;
    assign x_wr_data_mask = xd_on ? 32'hFFFF_FFFF : rp_data_on ? lw_mask : (cfg_inj == I_MASKINV && inj_active) ? ~mi_wr_data_mask :
                            (cfg_inj == I_MASKSH  && inj_active) ? {mi_wr_data_mask[30:0], 1'b1} : mi_wr_data_mask;
    assign y_cmd_ready    = n_cmd_ready & ~(cfg_inj == I_CRDYLOW && inj_active && blocked_q) & ~starve_c;
    assign y_wr_data_rdy  = n_wr_data_rdy & ~(cfg_inj == I_CRDYLOW && inj_active && blocked_q);
    wire   drop_now       = (cfg_inj == I_RDDROP) && inj_active && n_rd_data_valid && (nrd_ret == 2);
    assign y_rd_data_valid = (n_rd_data_valid & ~drop_now) | dup_q | early_q;
    assign y_rd_data_end   = y_rd_data_valid;
    assign y_rd_data       = early_q ? early_data :
                             (cfg_inj == I_RDBITM && inj_active && n_rd_data_valid) ? (n_rd_data ^ (256'd1 << 100)) : n_rd_data;
    always @(posedge clk) begin
        if (n_rd_data_valid) nrd_ret <= nrd_ret + 1;
        if (cmd_acc_x) ncmd_acc <= ncmd_acc + 1;
        stall_c <= (mi_cmd_en && !n_cmd_ready) ? stall_c + 1 : 0;
        stall_d <= (mi_wr_data_en && !n_wr_data_rdy) ? stall_d + 1 : 0;
        dupc_q  <= (cfg_inj == I_DUPCMD) && inj_active && cmd_acc_x && (ncmd_acc % 5 == 4) && !dupc_q;
        if (cmd_acc_x) begin cmd_prev <= x_cmd; addr_prev <= x_addr; end
        xd_q <= (cfg_inj == I_EXTRAWD) && inj_active && cmd_acc_x && x_cmd == 3'b000 && (ncmd_acc % 5 == 2) && !xd_q;
        if (x_wr_data_en) xd_data <= x_wr_data;
        if (cfg_inj == I_MEMFLIP && inj_active && !memflip_done && ncmd_acc >= 60 && lw_v && lw_addr[28:3] < WINB) begin ddr.flip_mem(lw_addr[28:3], 7); memflip_done <= 1'b1; end
        if (vfb_rd_data_valid) vfb_nrd <= vfb_nrd + 1;
        vfb_dup_q <= (cfg_inj == I_VFBDUP) && inj_active && vfb_rd_data_valid && (vfb_nrd % 50 == 49) && !vfb_dup_q;
        // stale replay: remember the last accepted native write, send it again 12 cycles after rst_n is released
        if (cmd_acc_x && x_cmd == 3'b000 && !rp_c) begin lw_addr <= x_addr; lw_v <= 1'b1; end
        if (x_wr_data_en && n_wr_data_rdy && !rp_d) begin lw_data <= x_wr_data; lw_mask <= x_wr_data_mask; end
        rst_prev <= rst_n_m; hrst_prev_c <= hresetn_m;
        if (cfg_inj == I_REPLAY && rst_n_m && !rst_prev && lw_v) begin rp_arm <= 1'b1; rp_delay <= 12; end
        if (cfg_inj == I_REPLAYH && hresetn_m && !hrst_prev_c && lw_v) begin rp_arm <= 1'b1; rp_delay <= 24; end
        if (rp_arm) begin
            if (rp_delay > 0) rp_delay <= rp_delay - 1; else begin rp_arm <= 1'b0; rp_c <= 1'b1; rp_d <= 1'b1; end
        end
        if (rp_c && rp_cmd_on && n_cmd_ready) rp_c <= 1'b0;
        if (rp_d && rp_data_on && n_wr_data_rdy) rp_d <= 1'b0;
        if (!rp_any) begin rp_c <= 1'b0; rp_d <= 1'b0; rp_arm <= 1'b0; end
        if (cfg_inj == I_CRDYLOW && inj_active && ncmd_acc >= 12) blocked_q <= 1'b1;
        dup_q   <= (cfg_inj == I_RDDUP) && inj_active && n_rd_data_valid && (nrd_ret == 2);
        early_q <= 1'b0;
        if (cfg_inj == I_RDEARLY && inj_active && !early_done && x_cmd_en && x_cmd == 3'b001 && !n_cmd_ready && lfsr[2:0] == 3'd0) begin
            early_q <= 1'b1; early_done <= 1'b1; early_data <= {8{32'hDEAD_0001}};
        end
    end
    initial begin xd_q = 1'b0; memflip_done = 1'b0; vfb_dup_q = 1'b0; xd_data = 256'd0; vfb_nrd = 0; lw_addr = 29'd0; lw_data = 256'd0; lw_mask = 32'd0; lw_v = 1'b0; hrst_prev_c = 1'b0; rp_arm = 1'b0; rp_c = 1'b0; rp_d = 1'b0; rst_prev = 1'b0; rp_delay = 0; stall_c = 0; stall_d = 0; dupc_q = 1'b0; cmd_prev = 3'd0; addr_prev = 29'd0; ncmd_acc = 0; nrd_ret = 0; blocked_q = 1'b0; dup_q = 1'b0; early_q = 1'b0; early_done = 1'b0; early_data = 256'd0; end

    // ------------------------------------------------------------------ the DUT
    wire         vfb_cmd_en, vfb_cmd_ready, vfb_wr_data_en, vfb_wr_data_rdy;
    wire [2:0]   vfb_cmd;
    wire [28:0]  vfb_addr;
    wire [255:0] vfb_wr_data, vfb_rd_data;
    wire [31:0]  vfb_wr_data_mask;
    reg          dma_desc_we, dma_start_valid, dma_start_ch, dma_ld_ready, dma_st_valid;
    reg  [7:0]   dma_desc_idx, dma_start_idx;
    reg  [63:0]  dma_desc_data;
    reg  [255:0] dma_st_data;
    wire         dma_ld_valid, dma_ld_last, dma_st_ready;
    wire [255:0] dma_ld_data;
    wire         dma_ch2_busy, dma_ch2_done, dma_ch2_error, dma_ch3_busy, dma_ch3_done, dma_ch3_error, dma_irq_done, dma_irq_error;
    wire [31:0]  dma_status;
    wire [4:0]   client_busy;
    wire [39:0]  client_credit;
    initial begin dma_desc_we = 1'b0; dma_start_valid = 1'b0; dma_start_ch = 1'b0; dma_ld_ready = 1'b1; dma_st_valid = 1'b0;
                  dma_desc_idx = 8'd0; dma_start_idx = 8'd0; dma_desc_data = 64'd0; dma_st_data = 256'd0; end

    eits_p10_ddr_subsys dut (
        .clk(clk), .rst_n(rst_n_d),
        .vfb_cmd_en(vfb_cmd_en), .vfb_cmd_ready(vfb_cmd_ready), .vfb_cmd(vfb_cmd), .vfb_addr(vfb_addr),
        .vfb_wr_data_en(vfb_wr_data_en), .vfb_wr_data_rdy(vfb_wr_data_rdy), .vfb_wr_data(vfb_wr_data),
        .vfb_wr_data_mask(vfb_wr_data_mask), .vfb_rd_data_valid(vfb_rd_data_valid), .vfb_rd_data(vfb_rd_data),
        .vfb_rd_data_end(vfb_rd_data_end),
        .dma_desc_we(dma_desc_we), .dma_desc_idx(dma_desc_idx), .dma_desc_data(dma_desc_data),
        .dma_start_valid(dma_start_valid & ~((cfg_inj == I_DMA0) && inj_active)), .dma_start_ch(dma_start_ch), .dma_start_idx(dma_start_idx),
        .dma_ld_valid(dma_ld_valid), .dma_ld_ready(dma_ld_ready), .dma_ld_data(dma_ld_data), .dma_ld_last(dma_ld_last),
        .dma_st_valid(dma_st_valid), .dma_st_ready(dma_st_ready), .dma_st_data(dma_st_data),
        .dma_ch2_busy(dma_ch2_busy), .dma_ch2_done(dma_ch2_done), .dma_ch2_error(dma_ch2_error),
        .dma_ch3_busy(dma_ch3_busy), .dma_ch3_done(dma_ch3_done), .dma_ch3_error(dma_ch3_error),
        .dma_irq_done(dma_irq_done), .dma_irq_error(dma_irq_error), .dma_status(dma_status),
        .hclk(hclk), .hresetn(hresetn_d), .hsel(d_hsel), .haddr(d_haddr), .htrans(d_htrans), .hwrite(d_hwrite),
        .hsize(d_hsize), .hburst(d_hburst), .hprot(d_hprot), .hwdata(d_hwdata),
        .hrdata(u_hrdata), .hready(u_hready), .hresp(u_hresp),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr), .mi_cmd_ready(y_cmd_ready),
        .mi_wr_data_rdy(y_wr_data_rdy), .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
        .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(y_rd_data), .mi_rd_data_valid(y_rd_data_valid), .mi_rd_data_end(y_rd_data_end), .mi_burst(mi_burst),
        .client_busy(client_busy), .client_credit(client_credit), .err(dut_err));

    // ------------------------------------------------------------------ the DDR3 native UI model (unmodified)
    ddr3_native_model ddr (
        .clk(clk), .rst_n(rst_n_m), .cmd(x_cmd), .cmd_en(x_cmd_en), .addr(x_addr), .cmd_ready(n_cmd_ready),
        .wr_data_rdy(n_wr_data_rdy), .wr_data(x_wr_data), .wr_data_en(x_wr_data_en), .wr_data_end(x_wr_data_end),
        .wr_data_mask(x_wr_data_mask), .rd_data(n_rd_data), .rd_data_valid(n_rd_data_valid), .rd_data_end(n_rd_data_end));

    // ------------------------------------------------------------------ VFB behavioural model (A6 only; held in reset otherwise)
    reg  vfb_rst_n, vin_clk, vout_clk, vin_vs_n, vin_de, vout_vs_n, vout_de;
    reg  [15:0] vin_data;
    wire        vfb_fifo_full, vfb_fifo_empty, vout_den;
    wire [15:0] vout_data;
    wire        vfb_wr_data_end_unused;
    initial begin vfb_rst_n = 1'b0; vin_clk = 1'b0; vout_clk = 1'b0; vin_vs_n = 1'b1; vin_de = 1'b0; vout_vs_n = 1'b1; vout_de = 1'b0; vin_data = 16'd0; end
    EITS_VFB_RGB565_TRIPLE_720P u_vfb (
        .I_rst_n(vfb_rst_n), .I_dma_clk(clk), .I_wr_halt(1'b0), .I_rd_halt(1'b0),
        .I_vin0_clk(vin_clk), .I_vin0_vs_n(vin_vs_n), .I_vin0_de(vin_de), .I_vin0_data(vin_data), .O_vin0_fifo_full(vfb_fifo_full),
        .I_vout0_clk(vout_clk), .I_vout0_vs_n(vout_vs_n), .I_vout0_de(vout_de), .O_vout0_den(vout_den), .O_vout0_data(vout_data),
        .O_vout0_fifo_empty(vfb_fifo_empty),
        .I_cmd_ready(vfb_cmd_ready), .O_cmd(vfb_cmd), .O_cmd_en(vfb_cmd_en), .O_addr(vfb_addr),
        .I_wr_data_rdy(vfb_wr_data_rdy), .O_wr_data_en(vfb_wr_data_en), .O_wr_data_end(vfb_wr_data_end_unused),
        .O_wr_data(vfb_wr_data), .O_wr_data_mask(vfb_wr_data_mask),
        .I_rd_data_valid(vfb_rd_data_valid | vfb_dup_q), .I_rd_data_end(vfb_rd_data_end | vfb_dup_q), .I_rd_data(vfb_rd_data),
        .I_init_calib_complete(vfb_rst_n));

    // ------------------------------------------------------------------ check infrastructure
    function isx(input [255:0] v); begin isx = $isunknown(v); end endfunction   // wrapper: Icarus mis-evaluates $isunknown on a direct concatenation
    integer ctx0, ctx1, ctx2, ctx3, ctx4, ctx5;                // scenario context printed with every mismatch
    initial begin ctx0 = 0; ctx1 = 0; ctx2 = 0; ctx3 = 0; ctx4 = 0; ctx5 = 0; end
    reg stop_req;
    initial stop_req = 1'b0;
    task automatic chk(input integer id, input ok);
        begin
            n_checks = n_checks + 1; g_chk[cur_grp] = g_chk[cur_grp] + 1;
            if (ok === 1'b1) chk_pass[id] = chk_pass[id] + 1;
            else begin
                n_errors = n_errors + 1; g_err[cur_grp] = g_err[cur_grp] + 1; chk_fail[id] = chk_fail[id] + 1;
                if (first_fail < 0) first_fail = id;
                if (chk_fail[id] <= maxprint)
                    $display("TB_P10_AHB64: MISMATCH %0s t=%0t grp=%0d hper=%0d cper=%0d ctx=%0d/%0d/%0d/%0d/%0d/%0d", cname[id], $time, cur_grp, hper, cper, ctx0, ctx1, ctx2, ctx3, ctx4, ctx5);
                if (cfg_stopfail != 0) stop_req = 1'b1;
            end
        end
    endtask
    task automatic chkd(input integer id, input ok, input [63:0] a, input [63:0] b);
        begin
            n_checks = n_checks + 1; g_chk[cur_grp] = g_chk[cur_grp] + 1;
            if (ok === 1'b1) chk_pass[id] = chk_pass[id] + 1;
            else begin
                n_errors = n_errors + 1; g_err[cur_grp] = g_err[cur_grp] + 1; chk_fail[id] = chk_fail[id] + 1;
                if (first_fail < 0) first_fail = id;
                if (chk_fail[id] <= maxprint)
                    $display("TB_P10_AHB64: MISMATCH %0s t=%0t grp=%0d a=%h b=%h hper=%0d cper=%0d phbin=%0d ctx=%0d/%0d/%0d/%0d/%0d/%0d", cname[id], $time, cur_grp, a, b, hper, cper, ph_bin, ctx0, ctx1, ctx2, ctx3, ctx4, ctx5);
                if (cfg_stopfail != 0) stop_req = 1'b1;
            end
        end
    endtask

    // ------------------------------------------------------------------ shadow of the DDR window (byte accurate through 256-bit beats)
    reg [255:0] shw [0:WINB-1];
    integer si;
    initial for (si = 0; si < WINB; si = si + 1) shw[si] = 256'd0;
    function [255:0] sh_get(input [25:0] beat);
        begin sh_get = (beat < WINB) ? shw[beat] : 256'd0; end
    endfunction
    function [63:0] wr_bytes(input [31:0] a, input [2:0] sz, input [63:0] busd);   // data bytes of a write, little endian, byte 0 first
        begin
            if (sz == 3'd3) wr_bytes = busd;
            else wr_bytes = a[2] ? {32'd0, busd[63:32]} : {32'd0, busd[31:0]};
        end
    endfunction
    function [63:0] rd_exp(input [31:0] a, input [2:0] sz);                         // expected hrdata of a legal read
        reg [255:0] b; reg [31:0] w;
        begin
            b = sh_get(a[30:5]);
            if (sz == 3'd3) rd_exp = b[64 * a[4:3] +: 64];
            else begin w = b[32 * a[4:2] +: 32]; rd_exp = a[2] ? {w, 32'd0} : {32'd0, w}; end
        end
    endfunction
    task automatic shadow_wr(input [31:0] a, input [2:0] sz, input [63:0] busd);
        integer j, nb, off; reg [63:0] by;
        begin
            nb = (sz == 3'd3) ? 8 : 4; off = a[4:0]; by = wr_bytes(a, sz, busd);
            if (a[30:5] < WINB) for (j = 0; j < nb; j = j + 1) shw[a[30:5]][8 * (off + j) +: 8] = by[8 * j +: 8];
        end
    endtask
    task automatic shadow_resync;                        // after the other masters (VFB, DMA) wrote into the model memory: take the model contents as the new reference
        integer b;
        begin for (b = 0; b < WINB; b = b + 1) shw[b] = ddr.mem[b]; end
    endtask
    // audit of the model memory (backdoor) against the shadow
    task automatic audit(input integer lo, input integer n);
        integer b, bad;
        begin
            bad = 0;
            for (b = lo; b < lo + n; b = b + 1) begin
                if (ddr.mem[b] !== shw[b]) begin
                    bad = bad + 1;
                    if (bad <= 2) $display("TB_P10_AHB64: AUDIT beat=%0d model=%h shadow=%h", b, ddr.mem[b], shw[b]);
                end
            end
            chkd(C_SB_AUDIT, bad == 0, bad, lo);
        end
    endtask

    // ------------------------------------------------------------------ pending-uncertain writes (timeouts, resets): the DDR may or may not have performed them
    integer pw_n;
    reg [25:0]  pw_beat [0:3];
    reg [31:0]  pw_mask [0:3];                           // byte enable (1 = written)
    reg [255:0] pw_old  [0:3];
    reg [255:0] pw_new  [0:3];
    integer late_perf, late_not;                         // observation: uncertain writes found performed / not performed
    task automatic pw_add(input [31:0] a, input [2:0] sz, input [63:0] busd);
        integer j, nb, off; reg [63:0] by;
        begin
            if (pw_n < 4 && a[30:5] < WINB) begin
                nb = (sz == 3'd3) ? 8 : 4; off = a[4:0]; by = wr_bytes(a, sz, busd);
                pw_beat[pw_n] = a[30:5]; pw_old[pw_n] = shw[a[30:5]]; pw_new[pw_n] = shw[a[30:5]]; pw_mask[pw_n] = 32'd0;
                for (j = 0; j < nb; j = j + 1) begin
                    pw_new[pw_n][8 * (off + j) +: 8] = by[8 * j +: 8]; pw_mask[pw_n][off + j] = 1'b1;
                end
                pw_n = pw_n + 1;
            end
        end
    endtask
    task automatic pw_reconcile;                         // call only when the DDR side is quiescent
        integer k, j, m; reg ok, byte_ok; reg [255:0] mb; reg changed;
        begin
            for (k = 0; k < pw_n; k = k + 1) begin
                mb = ddr.mem[pw_beat[k]]; ok = 1'b1; changed = 1'b0;
                for (j = 0; j < 32; j = j + 1) begin
                    // a byte may still hold the old value or the value of any pending write that covers it (several aborted writes may hit one beat)
                    byte_ok = (mb[8 * j +: 8] === shw[pw_beat[k]][8 * j +: 8]);          // current shadow: certain writes after the aborted one are already in it
                    if (!byte_ok) changed = 1'b1;
                    for (m = 0; m < pw_n; m = m + 1)
                        if (pw_beat[m] == pw_beat[k] && pw_mask[m][j] && mb[8 * j +: 8] === pw_new[m][8 * j +: 8]) byte_ok = 1'b1;
                    if (!byte_ok) ok = 1'b0;
                end
                if (!ok && chk_fail[C_SB_UNC] < 2) begin
                    $display("TB_P10_AHB64: PWDUMP n=%0d k=%0d beat=%0d model=%h", pw_n, k, pw_beat[k], mb);
                    for (m = 0; m < pw_n; m = m + 1) $display("TB_P10_AHB64:   pw%0d beat=%0d mask=%h old=%h new=%h", m, pw_beat[m], pw_mask[m], pw_old[m], pw_new[m]);
                end
                chkd(C_SB_UNC, ok, pw_beat[k], mb[63:0]);
                if (changed) late_perf = late_perf + 1; else late_not = late_not + 1;
            end
            for (k = 0; k < pw_n; k = k + 1) shw[pw_beat[k]] = ddr.mem[pw_beat[k]];
            pw_n = 0;
        end
    endtask

    // ------------------------------------------------------------------ expected native beats (derived from the AHB transfers)
    localparam integer EQN = 256;
    reg        e_wr   [0:EQN-1];
    reg [25:0] e_beat [0:EQN-1];
    reg [4:0]  e_off  [0:EQN-1];
    reg [3:0]  e_nb   [0:EQN-1];
    reg [63:0] e_data [0:EQN-1];
    reg        e_dv   [0:EQN-1];
    reg        e_gh   [0:EQN-1];                         // ghost: may or may not show up on the DDR side
    time       e_exp  [0:EQN-1];                         // ghost: latest time a native command for it may be ACCEPTED by the DDR
    time       e_pexp [0:EQN-1];                         // ghost: latest time a native command for it may START to be presented by the DUT
    reg        e_cdone[0:EQN-1];
    reg        e_ddone[0:EQN-1];
    integer    eq_tail, ec_ptr, ed_ptr;
    integer    ev_acc, ev_cmd, ev_wdat, ev_rdv, ev_hrdy;
    integer    obs_oob, obs_wcmd, obs_rcmd;
    reg        obs_strict;                               // 1: every native command belongs to the CPU
    reg        obs_filter_cpu;                           // A6: only commands inside the CPU region are matched
    integer    cpu_lo_beat, cpu_n_beats;
    initial begin eq_tail = 0; ec_ptr = 0; ed_ptr = 0; ev_acc = 0; ev_cmd = 0; ev_wdat = 0; ev_rdv = 0; ev_hrdy = 0;
                  obs_oob = 0; obs_wcmd = 0; obs_rcmd = 0; obs_strict = 1'b1; obs_filter_cpu = 1'b0; pw_n = 0; late_perf = 0; late_not = 0;
                  cpu_lo_beat = 0; cpu_n_beats = WINB; end

    function integer push_expect(input [31:0] a, input wr, input [2:0] sz);
        integer idx;
        begin
            idx = eq_tail % EQN;
            e_wr[idx] = wr; e_beat[idx] = a[30:5]; e_off[idx] = a[4:0]; e_nb[idx] = (sz == 3'd3) ? 4'd8 : 4'd4;
            e_data[idx] = 64'd0; e_dv[idx] = 1'b0; e_gh[idx] = 1'b0; e_exp[idx] = FOREVER; e_pexp[idx] = FOREVER; e_cdone[idx] = 1'b0; e_ddone[idx] = ~wr;
            push_expect = eq_tail;
            eq_tail = eq_tail + 1;
            if (eq_tail - ec_ptr > EQN - 4) begin       // runaway (no native traffic is arriving): drop the oldest, the checks have failed already
                e_cdone[ec_ptr % EQN] = 1'b1; e_ddone[ec_ptr % EQN] = 1'b1; ec_ptr = ec_ptr + 1;
            end
            if (eq_tail - ed_ptr > EQN - 4) begin e_ddone[ed_ptr % EQN] = 1'b1; ed_ptr = ed_ptr + 1; end
        end
    endfunction
    task automatic eq_norm;                              // advance the consumption pointers over finished entries
        begin
            while (ec_ptr < eq_tail && e_cdone[ec_ptr % EQN]) ec_ptr = ec_ptr + 1;
            while (ed_ptr < eq_tail && e_ddone[ed_ptr % EQN]) ed_ptr = ed_ptr + 1;
        end
    endtask
    task automatic eq_ghost(input integer eid, input time exp_t, input time pexp_t);
        integer idx;
        begin
            if (eid >= ec_ptr || eid >= ed_ptr) begin
                idx = eid % EQN;
                if (eid >= eq_tail - EQN + 4) begin e_gh[idx] = 1'b1; e_exp[idx] = exp_t; e_pexp[idx] = pexp_t; end
            end
        end
    endtask
    task automatic eq_ghost_all(input time exp_t, input time pexp_t);   // reset event: everything not completely consumed becomes a ghost
        integer k, idx, lo;
        begin
            lo = (ec_ptr < ed_ptr) ? ec_ptr : ed_ptr;
            for (k = lo; k < eq_tail; k = k + 1) begin
                idx = k % EQN;
                if (!(e_cdone[idx] && e_ddone[idx])) begin e_gh[idx] = 1'b1; e_exp[idx] = exp_t; e_pexp[idx] = pexp_t; end
            end
        end
    endtask
    task automatic dump_eq;
        integer k, idx;
        begin
            $display("TB_P10_AHB64: EQDUMP ec_ptr=%0d ed_ptr=%0d tail=%0d", ec_ptr, ed_ptr, eq_tail);
            for (k = ((ec_ptr < ed_ptr) ? ec_ptr : ed_ptr); k < eq_tail; k = k + 1) begin
                idx = k % EQN;
                $display("TB_P10_AHB64:   e%0d wr=%b beat=%0d off=%0d nb=%0d dv=%b gh=%b exp=%0t cdone=%b ddone=%b", k, e_wr[idx], e_beat[idx], e_off[idx], e_nb[idx], e_dv[idx], e_gh[idx], e_exp[idx], e_cdone[idx], e_ddone[idx]);
            end
        end
    endtask
    function integer eq_live_pending(input integer dummy);   // live (non ghost) entries still waiting for the DDR side
        integer k, idx, n;
        begin
            n = 0;
            for (k = ((ec_ptr < ed_ptr) ? ec_ptr : ed_ptr); k < eq_tail; k = k + 1) begin
                idx = k % EQN;
                if (!e_gh[idx] && !(e_cdone[idx] && e_ddone[idx])) n = n + 1;
            end
            eq_live_pending = n;
        end
    endfunction

    // ------------------------------------------------------------------ statistics
    integer st_n [0:23];                                 // per group (cur_grp * 3 + type): type 0 read, 1 write, 2 illegal access (ERROR)
    integer st_sum [0:23];
    integer st_min [0:23];
    integer st_max [0:23];
    integer hx_cnt;                                      // cycles with an unknown hrdata outside read-data cycles (information only)
    integer phf [0:15];                                  // read mismatches per phase bin
    integer tm_n, tm_min, tm_max, ff_n, ff_min, ff_max;  // timeout (error start) latency and fail-fast error latency, hclk cycles
    integer phb_cnt [0:15];
    integer xfer_total, n_err_resp, n_ill;
    integer si2;
    initial begin
        for (si2 = 0; si2 < 24; si2 = si2 + 1) begin st_n[si2] = 0; st_sum[si2] = 0; st_min[si2] = 1 << 30; st_max[si2] = 0; end
        for (si2 = 0; si2 < 16; si2 = si2 + 1) begin phb_cnt[si2] = 0; phf[si2] = 0; end
        hx_cnt = 0;
        tm_n = 0; tm_min = 1 << 30; tm_max = 0; ff_n = 0; ff_min = 1 << 30; ff_max = 0; xfer_total = 0; n_err_resp = 0; n_ill = 0;
    end
    task automatic stat_add(input integer cls, input integer lat);
        begin
            st_n[cls] = st_n[cls] + 1; st_sum[cls] = st_sum[cls] + lat;
            if (lat < st_min[cls]) st_min[cls] = lat;
            if (lat > st_max[cls]) st_max[cls] = lat;
        end
    endtask

    // ------------------------------------------------------------------ AHB monitor and scoreboard (master-side view of the bus)
    reg         allow_err;                               // scenario: ERROR on a legal transfer is acceptable
    reg         err_native_ok;                           // scenario: a legal transfer that got a fast ERROR may still have reached the DDR (reset scenarios)
    integer     wait_lim;                                // hclk cycles of HREADY low before the hang check fails
    reg         dp_first, dp_legal, dp_wr;
    reg  [31:0] dp_addr;
    reg  [2:0]  dp_size;
    reg  [63:0] dp_wd;
    integer     dp_wait, dp_eid;
    reg         mon_in_reset, mon_seen_reset;
    reg         pv_hold, pv_err1;
    reg         pv_sel, pv_wr; reg [1:0] pv_trans; reg [31:0] pv_addr; reg [2:0] pv_size, pv_burst; reg [3:0] pv_prot;
    reg         hang_flag;
    reg         dp_v_int;
    reg  [63:0] bfm_dp_wdata;                            // the data the BFM drives in the current data phase
    initial begin dp_v_int = 1'b0; bfm_dp_wdata = 64'd0; end
    initial begin allow_err = 1'b0; err_native_ok = 1'b0; wait_lim = 600; dp_first = 1'b0; dp_legal = 1'b0; dp_wr = 1'b0; dp_addr = 32'd0; dp_size = 3'd0;
                  dp_wd = 64'd0; dp_wait = 0; dp_eid = -1; mon_in_reset = 1'b1; mon_seen_reset = 1'b0; pv_hold = 1'b0; pv_err1 = 1'b0;
                  pv_sel = 1'b0; pv_wr = 1'b0; pv_trans = 2'b00; pv_addr = 32'd0; pv_size = 3'd0; pv_burst = 3'd0; pv_prot = 4'd0; hang_flag = 1'b0; end

    function legal_xfer(input [31:0] a, input [2:0] sz);
        begin legal_xfer = (sz == 3'd2 && a[1:0] == 2'b00) || (sz == 3'd3 && a[2:0] == 3'b000); end
    endfunction

    task automatic finish_xfer(input err);               // data phase of dp_* completes (error: second cycle of the ERROR response)
        reg [63:0] exd, got; reg lane_ok, oth_ok; integer lat, cls;
        begin
            lat = dp_wait + 1; xfer_total = xfer_total + 1;
            if (!dp_legal) begin
                n_ill = n_ill + 1;
                chkd(C_SB_ILL, err, dp_addr, dp_size);
                if (err) stat_add(cur_grp * 3 + 2, lat);
            end else if (err) begin
                n_err_resp = n_err_resp + 1;
                if (!allow_err) chkd(C_SB_UNEXP, 1'b0, dp_addr, lat);
                if (dp_wait >= 800)       begin eq_ghost(dp_eid, FOREVER, FOREVER); if (dp_wr) pw_add(dp_addr, dp_size, dp_wd); end
                else if (err_native_ok)   begin eq_ghost(dp_eid, $time + 6 * hper + 56 * cper, $time + 6 * hper + 12 * cper); if (dp_wr) pw_add(dp_addr, dp_size, dp_wd); end
                else                           eq_ghost(dp_eid, $time, $time);
            end else begin
                chk(C_SB_UNEXP, 1'b1);
                if (dp_wr) begin
                    shadow_wr(dp_addr, dp_size, dp_wd);
                    stat_add(cur_grp * 3 + 1, lat);
                end else begin
                    exd = rd_exp(dp_addr, dp_size); got = m_hrdata;
                    chk(C_AHB_RDKN, !isx(got));
                    if (dp_size == 3'd3) begin lane_ok = (got === exd); oth_ok = 1'b1; end
                    else if (dp_addr[2]) begin lane_ok = (got[63:32] === exd[63:32]); oth_ok = (got[31:0] === 32'd0); end
                    else                 begin lane_ok = (got[31:0] === exd[31:0]);   oth_ok = (got[63:32] === 32'd0); end
                    chkd(C_SB_RD, lane_ok, got, exd);
                    chkd(C_SB_RDOTH, oth_ok, got, exd);
                    if (!lane_ok) phf[ph_bin] = phf[ph_bin] + 1;
                    stat_add(cur_grp * 3 + 0, lat);
                end
            end
        end
    endtask

    task automatic mon_reset_event;                      // hresetn fell
        begin
            if (dp_v_int && dp_legal && dp_wr) pw_add(dp_addr, dp_size, bfm_dp_wdata);
            eq_ghost_all($time + 6 * hper + 56 * cper, $time + 6 * hper + 12 * cper);
        end
    endtask

    always @(posedge hclk) begin : mon_h
        reg rdy, rsp, acc; integer pb_i;
        rdy = m_hready; rsp = m_hresp;
        if (!hresetn_m) begin
            if (!mon_in_reset && mon_seen_reset) mon_reset_event;
            mon_in_reset = 1'b1; mon_seen_reset = 1'b1;
            dp_v_int = 1'b0; mon_dp_v = 1'b0; mon_ep2 = 1'b0; pv_hold = 1'b0; pv_err1 = 1'b0;
        end else if (mon_seen_reset) begin
            mon_in_reset = 1'b0;
            chkd(C_AHB_KNOWN, !isx({rdy, rsp}), rdy, rsp);
            if (isx(m_hrdata)) hx_cnt = hx_cnt + 1;
            // master rules: address/control stable while HREADY was low (an ERROR first cycle lets the master change to IDLE)
            if (pv_hold) begin
                if (pv_err1) chk(C_M_HOLD, (m_hsel === pv_sel && m_htrans === pv_trans && m_haddr === pv_addr && m_hwrite === pv_wr && m_hsize === pv_size &&
                                             m_hburst === pv_burst && m_hprot === pv_prot) || m_htrans === 2'b00);
                else        chk(C_M_HOLD,  m_hsel === pv_sel && m_htrans === pv_trans && m_haddr === pv_addr && m_hwrite === pv_wr && m_hsize === pv_size &&
                                             m_hburst === pv_burst && m_hprot === pv_prot);
            end
            // first cycle of a data phase: capture hwdata; later cycles: hwdata must be held while HREADY is low
            if (dp_v_int && dp_first) begin
                dp_wd = m_hwdata;
                if (dp_legal && dp_wr && dp_eid >= 0 && dp_eid >= eq_tail - EQN + 4) begin e_data[dp_eid % EQN] = wr_bytes(dp_addr, dp_size, dp_wd); e_dv[dp_eid % EQN] = 1'b1; end
                dp_first = 1'b0;
            end else if (dp_v_int && dp_wr) chk(C_M_WDHOLD, m_hwdata === dp_wd);
            // response to the transfer in its data phase
            if (mon_ep2) begin
                chkd(C_AHB_ERR2, rdy === 1'b1 && rsp === 1'b1, rdy, rsp);
                finish_xfer(1'b1);
                mon_ep2 = 1'b0; dp_v_int = 1'b0; mon_dp_v = 1'b0;
            end else if (dp_v_int) begin
                if (rsp === 1'b1) begin
                    chkd(C_AHB_ERR1, rdy === 1'b0, rdy, rsp);
                    if (rdy === 1'b0) begin
                        mon_ep2 = 1'b1;
                        if (dp_legal) begin
                            if (dp_wait >= 800) begin tm_n = tm_n + 1; if (dp_wait + 1 < tm_min) tm_min = dp_wait + 1; if (dp_wait + 1 > tm_max) tm_max = dp_wait + 1; end
                            else begin ff_n = ff_n + 1; if (dp_wait + 1 < ff_min) ff_min = dp_wait + 1; if (dp_wait + 1 > ff_max) ff_max = dp_wait + 1; end
                        end
                    end else begin finish_xfer(1'b1); dp_v_int = 1'b0; mon_dp_v = 1'b0; end
                end else if (rdy === 1'b1) begin
                    finish_xfer(1'b0); dp_v_int = 1'b0; mon_dp_v = 1'b0; ev_hrdy = ev_hrdy + 1;
                end else begin
                    dp_wait = dp_wait + 1;
                    if (dp_wait == wait_lim + 1) begin chkd(C_AHB_BOUND, 1'b0, dp_addr, dp_wait); hang_flag = 1'b1; end
                end
            end else begin
                chkd(C_AHB_IDLE, rdy === 1'b1 && rsp === 1'b0, rdy, rsp);
            end
            // address phase accepted in this cycle (HREADY high)
            acc = (rdy === 1'b1) && (m_hsel === 1'b1) && (m_htrans[1] === 1'b1);
            if (rdy === 1'b1 && acc) begin
                dp_v_int = 1'b1; mon_dp_v = 1'b1; mon_dp_wr = m_hwrite; mon_dp_w32 = (m_hsize == 3'd2); mon_dp_a2 = m_haddr[2]; dp_first = 1'b1; dp_wait = 0; dp_addr = m_haddr; dp_wr = m_hwrite; dp_size = m_hsize;
                dp_legal = legal_xfer(m_haddr, m_hsize); dp_eid = -1;
                pb_i = (($time - t_clk_edge) * 16) / cper; if (pb_i > 15) pb_i = 15; if (pb_i < 0) pb_i = 0;
                phb_cnt[pb_i] = phb_cnt[pb_i] + 1;
                if (dp_legal) begin dp_eid = push_expect(m_haddr, m_hwrite, m_hsize); ev_acc = ev_acc + 1; end
            end
            mon_dp_wait = dp_wait;
            pv_hold = (rdy === 1'b0) && (m_hsel === 1'b1) && (m_htrans !== 2'b00);
            pv_err1 = (rsp === 1'b1) && (rdy === 1'b0);
            pv_sel = m_hsel; pv_trans = m_htrans; pv_addr = m_haddr; pv_wr = m_hwrite; pv_size = m_hsize; pv_burst = m_hburst; pv_prot = m_hprot;
        end
    end
    // pv_hold must also cover BUSY slots: re-evaluated with htrans != IDLE

    // ------------------------------------------------------------------ native-UI observer (what the DDR model sees)
    // Native commands are matched in order against the queue of expected beats; write data is paired with write commands in order
    // (command k with data k, independent handshakes) and compared with the expected lane data and byte mask (1 = byte NOT written).
    localparam integer WQN = 64;
    integer     nw_c_q [0:WQN-1];                        // entry id matched by write command k (-1: not a CPU beat)
    reg [255:0] nw_d_q [0:WQN-1];
    reg [31:0]  nw_m_q [0:WQN-1];
    integer     nw_c_cnt, nw_d_cnt, nw_p;
    reg         o_in_reset, o_seen;
    time        pres_t;                                  // time the command now on the bus started to be presented
    reg         o_pv_ok, o_pv_c_en, o_pv_c_rdy, o_pv_w_en, o_pv_w_rdy;
    reg [2:0]   o_pv_cmd;
    reg [28:0]  o_pv_addr;
    reg [255:0] o_pv_wd;
    reg [31:0]  o_pv_wm;
    initial begin pres_t = 0; nw_c_cnt = 0; nw_d_cnt = 0; nw_p = 0; o_in_reset = 1'b1; o_seen = 1'b0; o_pv_ok = 1'b0; o_pv_c_en = 1'b0; o_pv_c_rdy = 1'b0;
                  o_pv_w_en = 1'b0; o_pv_w_rdy = 1'b0; o_pv_cmd = 3'd0; o_pv_addr = 29'd0; o_pv_wd = 256'd0; o_pv_wm = 32'd0; end

    // attribute one write pair (data + mask) to the entry E matched by its command.  Several entries may share (type, beat) - for example the beats of
    // a dword burst, or a ghost left by a reset in front of a live access - so when the data of the pair does not fit E but fits an older ghost write
    // to the same beat, the pair belongs to the ghost (the DDR performed the aborted write) and E keeps waiting for its own command.
    function pair_ok(input integer E, input [255:0] d, input [31:0] m);
        integer j, nb, off; reg [31:0] exm; reg dok;
        begin
            nb = e_nb[E % EQN]; off = e_off[E % EQN];
            exm = ~(((32'd1 << nb) - 1) << off);
            dok = 1'b1;
            for (j = 0; j < nb; j = j + 1) if (d[8 * (off + j) +: 8] !== e_data[E % EQN][8 * j +: 8]) dok = 1'b0;
            pair_ok = dok && (m === exm);
        end
    endfunction
    task automatic obs_pair(input integer E, input [255:0] d, input [31:0] m);
        integer j, nb, off, g, alt; reg [31:0] exm; reg dok;
        begin
            if (E >= 0) begin
                alt = -1;
                if (e_dv[E % EQN] && !pair_ok(E, d, m)) begin
                    for (g = ((ec_ptr < ed_ptr) ? ec_ptr : ed_ptr); g < E && alt < 0; g = g + 1)
                        if (e_gh[g % EQN] && !e_ddone[g % EQN] && e_wr[g % EQN] && e_beat[g % EQN] == e_beat[E % EQN] && e_dv[g % EQN] && pair_ok(g, d, m)) alt = g;
                end
                if (alt >= 0) begin
                    e_cdone[alt % EQN] = 1'b1; e_ddone[alt % EQN] = 1'b1;              // the aborted write of the ghost was performed after all
                    e_cdone[E % EQN] = 1'b0; if (ec_ptr > E) ec_ptr = E;
                    chk(C_OBS_MASK, 1'b1); chk(C_OBS_WDATA, 1'b1);
                end else begin
                    nb = e_nb[E % EQN]; off = e_off[E % EQN];
                    exm = ~(((32'd1 << nb) - 1) << off);
                    if (!e_dv[E % EQN]) chkd(C_OBS_UNXD, 1'b0, E, 0);
                    else begin
                        dok = 1'b1;
                        for (j = 0; j < nb; j = j + 1) if (d[8 * (off + j) +: 8] !== e_data[E % EQN][8 * j +: 8]) dok = 1'b0;
                        chkd(C_OBS_MASK, m === exm, m, exm);
                        chkd(C_OBS_WDATA, dok, d[63:0], e_data[E % EQN]);
                    end
                    e_ddone[E % EQN] = 1'b1;
                end
            end
        end
    endtask

    // match a native command with the expected beats: the oldest live entry first (it must match), an older ghost with the same
    // signature stays available; when no live entry matches, the oldest matching unexpired ghost takes the command
    task automatic obs_cmd(input [2:0] c, input [28:0] a, output integer E);
        integer k, idx, L, G, found; reg wr, in_cpu;
        begin
            wr = (c == 3'b000); E = -1; found = -1; L = -1; G = -1; k = ec_ptr;
            in_cpu = !obs_filter_cpu || (a[28:3] >= cpu_lo_beat && a[28:3] < cpu_lo_beat + cpu_n_beats);
            chkd(C_OBS_CODE, c == 3'b000 || c == 3'b001, c, a);
            chkd(C_OBS_ALIGN, a[2:0] == 3'b000, a, c);
            if (!obs_filter_cpu) begin
                if (wr) obs_wcmd = obs_wcmd + 1; else obs_rcmd = obs_rcmd + 1;
                if (a >= 29'h0180000) obs_oob = obs_oob + 1;
            end
            if (in_cpu) begin
                while (k < eq_tail && L < 0) begin
                    idx = k % EQN;
                    if (e_cdone[idx]) k = k + 1;
                    else if (e_gh[idx] && ((e_exp[idx] != FOREVER && $time > e_exp[idx]) || (e_pexp[idx] != FOREVER && pres_t > e_pexp[idx]))) begin e_cdone[idx] = 1'b1; e_ddone[idx] = 1'b1; k = k + 1; end
                    else if (e_gh[idx]) begin
                        if (G < 0 && e_wr[idx] == wr && e_beat[idx] == a[28:3]) G = k;
                        k = k + 1;
                    end else L = k;
                end
                if (L >= 0 && e_wr[L % EQN] == wr && e_beat[L % EQN] == a[28:3]) found = L;
                else if (G >= 0) found = G;
                if (found >= 0) begin
                    chk(C_OBS_CMD, 1'b1); chk(C_OBS_UNXC, 1'b1);
                    for (k = ec_ptr; k < found; k = k + 1) begin                       // older ghosts of another signature can no longer be performed
                        idx = k % EQN;
                        if (!e_cdone[idx] && e_gh[idx] && !(e_wr[idx] == wr && e_beat[idx] == a[28:3])) begin e_cdone[idx] = 1'b1; e_ddone[idx] = 1'b1; end
                        else if (!e_cdone[idx] && e_gh[idx] && found == G) begin e_cdone[idx] = 1'b1; e_ddone[idx] = 1'b1; end
                    end
                    e_cdone[found % EQN] = 1'b1; E = found; ev_cmd = ev_cmd + 1;
                    if (!wr) e_ddone[found % EQN] = 1'b1;
                end else if (L >= 0) begin
                    chkd(C_OBS_CMD, 1'b0, {c, 29'd0, a}, {e_wr[L % EQN], 5'd0, e_beat[L % EQN]});
                    e_cdone[L % EQN] = 1'b1; e_ddone[L % EQN] = 1'b1;                  // resynchronise on the head entry
                end else begin
                    chkd(C_OBS_UNXC, 1'b0, {c, 29'd0, a}, eq_tail - ec_ptr);
                end
                eq_norm;
            end
        end
    endtask

    always @(posedge clk) begin : obs_n
        reg acc_c, acc_d; integer E;
        if (!rst_n_m) begin
            if (!o_in_reset && o_seen) begin
                eq_ghost_all($time + 3 * cper, $time + 3 * cper);
                nw_c_cnt = 0; nw_d_cnt = 0; nw_p = 0;                            // the model drops its queues in reset
            end
            o_in_reset = 1'b1; o_seen = 1'b1; o_pv_ok = 1'b0;
        end else if (o_seen) begin
            o_in_reset = 1'b0;
            chkd(C_OBS_KN, !isx({x_cmd_en, x_wr_data_en, x_wr_data_end, x_burst, n_cmd_ready, n_wr_data_rdy}), x_cmd_en, x_wr_data_en);
            chkd(C_DUT_KN, !isx({s_err, client_busy}), s_err, client_busy);
            chkd(C_DUT_ERR, s_err === 5'd0, s_err, 0);
            if (o_pv_ok && o_pv_c_en && !o_pv_c_rdy) chk(C_OBS_CSTAB, x_cmd_en === 1'b1 && x_cmd === o_pv_cmd && x_addr === o_pv_addr);
            if (o_pv_ok && o_pv_w_en && !o_pv_w_rdy) chk(C_OBS_WSTAB, x_wr_data_en === 1'b1 && x_wr_data === o_pv_wd && x_wr_data_mask === o_pv_wm);
            chk(C_OBS_END, x_wr_data_end === x_wr_data_en);
            if (x_cmd_en === 1'b1) chk(C_OBS_BURST, x_burst === 1'b1);
            if (x_cmd_en === 1'b1 && (!o_pv_c_en || o_pv_c_rdy)) pres_t = $time;
            acc_c = (x_cmd_en === 1'b1) && (n_cmd_ready === 1'b1);
            acc_d = (x_wr_data_en === 1'b1) && (n_wr_data_rdy === 1'b1);
            if (acc_c) begin
                obs_cmd(x_cmd, x_addr, E);
                if (x_cmd == 3'b000) begin nw_c_q[nw_c_cnt % WQN] = E; nw_c_cnt = nw_c_cnt + 1; end
            end
            if (acc_d) begin
                nw_d_q[nw_d_cnt % WQN] = x_wr_data; nw_m_q[nw_d_cnt % WQN] = x_wr_data_mask; nw_d_cnt = nw_d_cnt + 1; ev_wdat = ev_wdat + 1;
            end
            while (nw_p < nw_c_cnt && nw_p < nw_d_cnt) begin
                obs_pair(nw_c_q[nw_p % WQN], nw_d_q[nw_p % WQN], nw_m_q[nw_p % WQN]);
                nw_p = nw_p + 1;
            end
            if (n_rd_data_valid === 1'b1) ev_rdv = ev_rdv + 1;
            o_pv_ok = 1'b1; o_pv_c_en = (x_cmd_en === 1'b1); o_pv_c_rdy = (n_cmd_ready === 1'b1); o_pv_w_en = (x_wr_data_en === 1'b1); o_pv_w_rdy = (n_wr_data_rdy === 1'b1);
            o_pv_cmd = x_cmd; o_pv_addr = x_addr; o_pv_wd = x_wr_data; o_pv_wm = x_wr_data_mask;
        end
    end

    // ------------------------------------------------------------------ AHB-Lite master BFM: slot program, pipelined execution
    localparam integer NS = 2048;
    reg [1:0]  s_trans [0:NS-1];                         // 0 IDLE, 1 BUSY, 2 NONSEQ, 3 SEQ
    reg        s_sel   [0:NS-1];
    reg [31:0] s_addr  [0:NS-1];
    reg        s_wr    [0:NS-1];
    reg [2:0]  s_size  [0:NS-1];
    reg [2:0]  s_burst [0:NS-1];
    reg [3:0]  s_prot  [0:NS-1];
    reg [63:0] s_wd    [0:NS-1];
    reg        r_done  [0:NS-1];
    reg        r_err   [0:NS-1];
    reg [63:0] r_rd    [0:NS-1];
    integer    r_wait  [0:NS-1];
    integer    ns;
    integer    bfm_cancels;                              // error policy 1: next transfers cancelled by IDLE in the second ERROR cycle
    integer    bfm_pol;                                  // 0: continue after an ERROR, 1: cancel the next NONSEQ (IDLE in the second ERROR cycle)
    reg        bfm_abort, bfm_rst_abort;
    initial begin bfm_cancels = 0; ns = 0; bfm_pol = 0; bfm_abort = 1'b0; bfm_rst_abort = 1'b0; end

    task automatic sl_clear; begin ns = 0; end endtask
    task automatic sl_add(input [1:0] t, input sel, input [31:0] a, input wr, input [2:0] sz, input [2:0] bu, input [63:0] wd);
        begin
            if (ns < NS) begin
                s_trans[ns] = t; s_sel[ns] = sel; s_addr[ns] = a; s_wr[ns] = wr; s_size[ns] = sz; s_burst[ns] = bu; s_prot[ns] = rnd(0); s_wd[ns] = wd;
                ns = ns + 1;
            end
        end
    endtask
    task automatic sl_idle(input integer n);
        integer i;
        begin for (i = 0; i < n; i = i + 1) sl_add(2'b00, rnd(0), rnd(0), rnd(0), rnd(0), rnd(0), 64'd0); end
    endtask
    function [63:0] jw(input integer dummy);
        reg [31:0] hi, lo;
        begin hi = rnd(0); lo = rnd(0); jw = {hi, lo}; end
    endfunction
    function [63:0] lane_wd(input [31:0] a, input [2:0] sz, input [63:0] val);   // bus value of a write: data in the lane of the address, junk in the other lane
        reg [31:0] j;
        begin
            j = rnd(0);
            if (sz == 3'd3) lane_wd = val;
            else lane_wd = a[2] ? {val[31:0], j} : {j, val[31:0]};
        end
    endfunction
    task automatic sl_single(input [31:0] a, input wr, input [2:0] sz, input [63:0] val);
        begin sl_add(2'b10, 1'b1, a, wr, sz, rr(4) == 0 ? 3'd1 : 3'd0, lane_wd(a, sz, val)); end
    endtask
    task automatic sl_foreign(input integer n);          // transfers addressed to another slave (hsel = 0): must be ignored
        integer i;
        begin for (i = 0; i < n; i = i + 1) sl_add(rr(2) ? 2'b10 : 2'b11, 1'b0, rnd(0), rnd(0), rr(4) + 1, rnd(0), jw(0)); end
    endtask
    // burst: hb 0 SINGLE 1 INCR 2 WRAP4 3 INCR4 4 WRAP8 5 INCR8 6 WRAP16 7 INCR16; the INCR 1 KB rule is applied to the start address
    task automatic sl_burst(input [31:0] a0, input wr, input [2:0] sz, input [2:0] hb, input integer nin, input integer busy_pct, input [63:0] v0,
                            output integer nbeats);
        integer nb, n, i, tot, bz; reg [31:0] a, base, a1; reg wrap;
        begin
            nb = (sz == 3'd3) ? 8 : 4;
            case (hb)
                3'd0: n = 1;
                3'd1: n = (nin < 1) ? 1 : nin;
                3'd2, 3'd3: n = 4;
                3'd4, 3'd5: n = 8;
                default: n = 16;
            endcase
            wrap = (hb == 3'd2 || hb == 3'd4 || hb == 3'd6);
            tot = n * nb;
            a1 = a0 & ~(nb - 1);
            if (!wrap) a1 = (a1 & ~32'd1023) | (((a1 & 32'd1023) % (1024 - tot + nb)) & ~(nb - 1));
            base = a1 & ~(tot - 1);
            a = a1;
            for (i = 0; i < n; i = i + 1) begin
                if (i > 0) begin
                    bz = 0;
                    while (rr(100) < busy_pct && bz < 3) begin sl_add(2'b01, 1'b1, a, wr, sz, hb, jw(0)); bz = bz + 1; end
                end
                sl_add(i == 0 ? 2'b10 : 2'b11, 1'b1, a, wr, sz, hb, lane_wd(a, sz, v0 ^ {i[31:0], 32'd0} ^ (i * 64'h9E3779B97F4A7C15)));
                a = wrap ? (base + ((a - base + nb) % tot)) : (a + nb);
            end
            nbeats = n;
        end
    endtask

    reg bfm_nowait;                                      // 1: the next bus_run drives its first address phase immediately (caller is right after a clock edge)
    initial bfm_nowait = 1'b0;
    task automatic bus_run;                              // executes slots 0..ns-1 (pipelined AHB-Lite master), results in r_*
        integer ai, di, wc, i; reg dv, cancel, rdy, rsp;
        begin
            for (i = 0; i < ns; i = i + 1) begin r_done[i] = 1'b0; r_err[i] = 1'b0; r_wait[i] = 0; r_rd[i] = 64'd0; end
            bfm_abort = 1'b0; bfm_rst_abort = 1'b0; ai = 0; di = 0; dv = 1'b0; cancel = 1'b0; wc = 0; hang_flag = 1'b0;
            if (!bfm_nowait) begin @(posedge hclk); #(SKEW); end
            bfm_nowait = 1'b0;
            while (!bfm_abort && !stop_req && (ai < ns || dv)) begin
                if (ai < ns && !cancel) begin
                    m_hsel = s_sel[ai]; m_haddr = s_addr[ai]; m_htrans = s_trans[ai]; m_hwrite = s_wr[ai]; m_hsize = s_size[ai];
                    m_hburst = s_burst[ai]; m_hprot = s_prot[ai];
                end else begin
                    m_hsel = rnd(0); m_haddr = rnd(0); m_htrans = 2'b00; m_hwrite = rnd(0); m_hsize = rnd(0); m_hburst = rnd(0); m_hprot = rnd(0);
                end
                if (dv && s_wr[di]) begin m_hwdata = s_wd[di]; bfm_dp_wdata = s_wd[di]; end
                else begin m_hwdata = jw(0); bfm_dp_wdata = m_hwdata; end
                if (cfg_inj == I_BFMHOLD && inj_active && wc == 3 && ai < ns && !cancel) m_haddr = s_addr[ai] ^ 32'h100;        // self-test: the master breaks its own hold rule
                if (cfg_inj == I_BFMWD && inj_active && wc == 2 && dv && s_wr[di]) m_hwdata = s_wd[di] ^ 64'h1;
                @(posedge hclk);
                if (!hresetn_m) begin bfm_abort = 1'b1; bfm_rst_abort = 1'b1; end
                else begin
                    rdy = (m_hready === 1'b1); rsp = (m_hresp === 1'b1);
                    if (rdy) begin
                        if (dv) begin r_done[di] = 1'b1; r_err[di] = rsp; r_rd[di] = m_hrdata; r_wait[di] = wc; end
                        if (!cancel && ai < ns) begin
                            if (s_sel[ai] && s_trans[ai][1]) begin di = ai; dv = 1'b1; end else dv = 1'b0;
                            ai = ai + 1;
                        end else dv = 1'b0;
                        cancel = 1'b0; wc = 0;
                    end else begin
                        wc = wc + 1;
                        if (dv && rsp && bfm_pol == 1 && ai < ns && s_trans[ai] == 2'b10) begin cancel = 1'b1; bfm_cancels = bfm_cancels + 1; end
                        if (wc > wait_lim) bfm_abort = 1'b1;
                    end
                end
                #(SKEW);
            end
            m_hsel = 1'b0; m_htrans = 2'b00; m_hwrite = 1'b0; m_hwdata = 64'd0; bfm_dp_wdata = 64'd0;
            if (bfm_abort && !bfm_rst_abort) begin hang_flag = 1'b1; chkd(C_TB_HANG, 1'b0, ai, wc); end
        end
    endtask

    // one single transfer, results in r_err[0] / r_rd[0] / r_wait[0]
    task automatic acc1(input [31:0] a, input wr, input [2:0] sz, input [63:0] val);
        begin sl_clear; sl_single(a, wr, sz, val); bus_run; end
    endtask

    // quiesce: let posted/late activity of the DDR side finish, then check that everything accepted reached the DDR
    task automatic quiesce(input integer n);
        begin
            ccy(n); hcy(6); eq_norm;
            if (eq_live_pending(0) != 0 && chk_fail[C_OBS_DRAIN] < 2) dump_eq;
            chkd(C_OBS_DRAIN, eq_live_pending(0) == 0, eq_live_pending(0), eq_tail);
            if (obs_strict && !obs_filter_cpu) chkd(C_OBS_UNXD, nw_c_cnt == nw_d_cnt, nw_c_cnt, nw_d_cnt);
        end
    endtask
    task automatic count_check;                          // model counters against the observer (strict mode only)
        begin
            if (obs_strict && !obs_filter_cpu) begin
                chkd(C_OBS_CNT, ddr.n_wr_cmd == obs_wcmd && ddr.n_rd_cmd == obs_rcmd && ddr.n_oob == obs_oob, ddr.n_wr_cmd, obs_wcmd);
                chkd(C_OBS_CNT, ddr.n_bad_cmd == 0 && ddr.n_misal == 0 && ddr.n_end_bad == 0 && ddr.n_wc_over == 0 && ddr.n_wd_over == 0, ddr.n_bad_cmd, ddr.n_misal);
            end
        end
    endtask

    // ------------------------------------------------------------------ scenario helpers
    // probe beats: 256 beats with known data (0..127 recovery probes, 128..255 reset stream); recovery loops read a different one at every try (a ghost of an earlier try can never be mistaken for a later one)
    localparam integer PB0 = 9000;
    function [63:0] pb_data(input integer b);
        reg [31:0] hi, lo;
        begin hi = 32'hB0B0_0000 + b; lo = 32'h5A5A_0000 ^ (b * 32'h0001_0101); pb_data = {hi, lo}; end
    endfunction
    task automatic probe_init;
        integer i;
        begin
            sl_clear;
            for (i = 0; i < 256; i = i + 1) begin sl_single(beat_addr(PB0 + i, 8), 1'b1, 3'd3, pb_data(PB0 + i)); if (ns > NS - 4) begin bus_run; sl_clear; end end
            bus_run;
        end
    endtask
    task automatic probe_ok(input integer tag, input integer maxtry, output integer ntry, output reg okf, output [63:0] pdx);
        reg [31:0] pa; integer bi;
        begin
            ntry = 0; okf = 1'b0; pdx = 64'd0;
            while (!okf && ntry < maxtry) begin
                bi = PB0 + ((tag * 7 + ntry) % 128); pa = beat_addr(bi, 8); pdx = pb_data(bi);
                acc1(pa, 1'b0, 3'd3, 64'd0); okf = r_done[0] && !r_err[0] && (r_rd[0] === pdx); ntry = ntry + 1;
                if (!okf) hcy(3);
            end
        end
    endtask
    integer hot [0:63];
    integer hot_i;
    task automatic set_region(input integer lo, input integer n);
        begin cpu_lo_beat = lo; cpu_n_beats = n; end
    endtask
    task automatic pool_init;
        begin for (hot_i = 0; hot_i < 64; hot_i = hot_i + 1) hot[hot_i] = cpu_lo_beat + rr(cpu_n_beats); end
    endtask
    function [31:0] pick_addr(input [2:0] sz);
        reg [4:0] off; integer beat;
        begin
            if (rr(100) < 70) beat = hot[rr(64)]; else beat = cpu_lo_beat + rr(cpu_n_beats);
            off = rnd(0);
            if (sz == 3'd3) off[2:0] = 3'b000; else off[1:0] = 2'b00;
            pick_addr = {1'b0, beat[25:0], off};
        end
    endfunction
    function [31:0] beat_addr(input integer beat, input integer boff);   // byte address of a beat plus an offset
        begin beat_addr = {1'b0, beat[25:0], 5'd0} + boff; end
    endfunction
    task automatic model_rand;                           // random DDR model timing and ready-skew mode
        integer c;
        begin
            c = rr(5);
            case (c)
                0: begin ddr.lat_min = 9;  ddr.lat_max = 21; end
                1: begin ddr.lat_min = 1;  ddr.lat_max = 1;  end
                2: begin ddr.lat_min = 4;  ddr.lat_max = 40; end
                3: begin ddr.lat_min = 30; ddr.lat_max = 60; end
                default: begin ddr.lat_min = 12; ddr.lat_max = 12; end
            endcase
            c = rr(4);
            case (c)
                0: begin ddr.p_cmd = 256; ddr.p_data = 256; end
                1: begin ddr.p_cmd = 200; ddr.p_data = 200; end
                2: begin ddr.p_cmd = 90;  ddr.p_data = 140; end
                default: begin ddr.p_cmd = 40; ddr.p_data = 60; end
            endcase
            ddr.mode = rr(5);
        end
    endtask
    task automatic model_default;
        begin
            ddr.lat_min = (cfg_latmin > 0) ? cfg_latmin : 9; ddr.lat_max = (cfg_latmax > 0) ? cfg_latmax : 21;
            ddr.p_cmd = (cfg_pcmd > 0) ? cfg_pcmd : 200; ddr.p_data = (cfg_pdata > 0) ? cfg_pdata : 200; ddr.mode = 0; ddr.stall_all = 1'b0; ddr.drop_reads = 1'b0;
        end
    endtask
    task automatic rand_batch(input integer n, input integer pct_wr, input integer pct_foreign, input integer maxgap, input integer pct_burst);
        integer i, k, g, dummy; reg [31:0] a; reg [2:0] sz; reg wr;
        begin
            sl_clear;
            for (i = 0; i < n && ns < NS - 48; i = i + 1) begin
                g = rr(100);
                if (g < 50) k = 0; else if (g < 80) k = 1 + rr(3); else if (g < 95) k = 4 + rr(17); else k = 21 + rr(40);
                if (k > maxgap) k = maxgap;
                sl_idle(k);
                if (rr(100) < pct_foreign) sl_foreign(1 + rr(2));
                sz = rr(2) ? 3'd3 : 3'd2; wr = (rr(100) < pct_wr); a = pick_addr(sz);
                if (rr(100) < pct_burst) sl_burst(a, wr, sz, rr(8), 1 + rr(8), 20, jw(0), dummy);
                else sl_single(a, wr, sz, jw(0));
            end
            bus_run;
        end
    endtask
    // explicit read with a constant expectation (independent of the shadow code path)
    task automatic ex_rd(input integer id, input [31:0] a, input [2:0] sz, input [63:0] expv, input [63:0] msk);
        begin
            acc1(a, 1'b0, sz, 64'd0);
            chkd(id, r_done[0] && !r_err[0] && ((r_rd[0] & msk) === (expv & msk)), r_rd[0], expv);
        end
    endtask

    // ------------------------------------------------------------------ A1 basic
    task automatic a1_lane(input integer nbeats);
        integer t, q, w, i, beat; reg [31:0] base; reg [63:0] dq [0:3]; reg [31:0] wv; reg [31:0] wd;
        begin
            for (t = 0; t < nbeats; t = t + 1) begin
                beat = cpu_lo_beat + rr(cpu_n_beats); base = beat_addr(beat, 0);
                for (q = 0; q < 4; q = q + 1) begin dq[q] = jw(0); acc1(base + 8 * q, 1'b1, 3'd3, dq[q]); end
                for (q = 0; q < 4; q = q + 1) ex_rd(C_A1_LDW, base + 8 * q, 3'd3, dq[q], 64'hFFFF_FFFF_FFFF_FFFF);
                for (w = 0; w < 8; w = w + 1) begin
                    wd = dq[w / 2] >> (32 * (w % 2));
                    if (w % 2 == 0) ex_rd(C_A1_LLO, base + 4 * w, 3'd2, {32'd0, wd}, 64'h0000_0000_FFFF_FFFF);
                    else            ex_rd(C_A1_LHI, base + 4 * w, 3'd2, {wd, 32'd0}, 64'hFFFF_FFFF_0000_0000);
                end
                for (i = 0; i < 8; i = i + 1) begin                     // word writes in a scrambled order: only the addressed bytes may change
                    w = (i * 3 + t) % 8; wv = rnd(0);
                    acc1(base + 4 * w, 1'b1, 3'd2, {32'd0, wv});
                    if (w % 2 == 0) dq[w / 2][31:0] = wv; else dq[w / 2][63:32] = wv;
                    for (q = 0; q < 4; q = q + 1) ex_rd(C_A1_BE, base + 8 * q, 3'd3, dq[q], 64'hFFFF_FFFF_FFFF_FFFF);
                end
                for (w = 0; w < 8; w = w + 1) begin                     // word reads after the word writes, both lanes again
                    wd = dq[w / 2] >> (32 * (w % 2));
                    if (w % 2 == 0) ex_rd(C_A1_LLO, base + 4 * w, 3'd2, {32'd0, wd}, 64'h0000_0000_FFFF_FFFF);
                    else            ex_rd(C_A1_LHI, base + 4 * w, 3'd2, {wd, 32'd0}, 64'hFFFF_FFFF_0000_0000);
                end
            end
        end
    endtask

    // write burst then read burst over the same addresses, explicit comparison of every beat
    task automatic a1_burst_case(input [2:0] hb, input [2:0] sz, input integer nin, input integer busy);
        integer i, n, k, nbt; reg [31:0] a, ad [0:31]; reg [63:0] val [0:31]; reg [63:0] ex; reg ok; integer kb, wrs;
        begin
            a = pick_addr(sz);
            sl_clear; kb = ns;
            sl_burst(a, 1'b1, sz, hb, nin, busy, jw(0), n);
            // remember the beat addresses and data (BUSY slots carry no transfer)
            k = 0;
            for (i = kb; i < ns; i = i + 1) if (s_trans[i][1]) begin ad[k] = s_addr[i]; val[k] = wr_bytes(s_addr[i], s_size[i], s_wd[i]); k = k + 1; end
            nbt = k;
            if (hb == 3'd0 || rr(2) == 0) sl_idle(rr(3));
            wrs = ns;
            for (i = 0; i < nbt; i = i + 1) sl_add(i == 0 ? 2'b10 : 2'b11, 1'b1, ad[i], 1'b0, sz, (hb == 3'd0) ? 3'd0 : ((hb == 3'd1) ? 3'd1 : hb), 64'd0);
            bus_run;
            ok = 1'b1;
            // slots of the read burst: index mapping through the non-BUSY slots (reads carry no BUSY in this construction)
            for (i = 0; i < nbt; i = i + 1) begin
                ex = (sz == 3'd3) ? val[i] : (ad[i][2] ? {val[i][31:0], 32'd0} : {32'd0, val[i][31:0]});
                if (!(r_done[wrs + i] && !r_err[wrs + i] && ((sz == 3'd3) ? (r_rd[wrs + i] === ex) :
                        (ad[i][2] ? (r_rd[wrs + i][63:32] === ex[63:32]) : (r_rd[wrs + i][31:0] === ex[31:0]))))) ok = 1'b0;
            end
            chkd(C_A1_BURST, ok, a, nbt);
        end
    endtask

    task automatic a1_raw(input integer ncase);
        integer c; reg [31:0] a; reg [63:0] wq; reg [31:0] ww; reg ok; reg [63:0] w2;
        begin
            for (c = 0; c < ncase; c = c + 1) begin
                sl_clear; a = pick_addr(3'd3); wq = jw(0);
                if (c % 3 == 0) begin                           // dword write, then dword and both word reads, zero idle cycles
                    sl_single(a, 1'b1, 3'd3, wq); sl_single(a, 1'b0, 3'd3, 64'd0); sl_single(a, 1'b0, 3'd2, 64'd0); sl_single(a + 4, 1'b0, 3'd2, 64'd0);
                    bus_run;
                    ok = r_done[3] && !r_err[1] && !r_err[2] && !r_err[3] && (r_rd[1] === wq) && (r_rd[2][31:0] === wq[31:0]) && (r_rd[3][63:32] === wq[63:32]);
                end else if (c % 3 == 1) begin                  // word write in each half, then the dword read
                    ww = rnd(0); w2 = {rnd(0), rnd(0)};
                    sl_single(a, 1'b1, 3'd3, wq); sl_single(a + 4, 1'b1, 3'd2, {32'd0, ww}); sl_single(a, 1'b0, 3'd3, 64'd0);
                    bus_run;
                    ok = r_done[2] && !r_err[2] && (r_rd[2] === {ww, wq[31:0]});
                end else begin                                  // write, read, write, read of the same word (direction changes with zero idle)
                    ww = rnd(0);
                    sl_single(a + 4, 1'b1, 3'd2, {32'd0, ww}); sl_single(a + 4, 1'b0, 3'd2, 64'd0); sl_single(a + 4, 1'b1, 3'd2, {32'd0, ~ww}); sl_single(a + 4, 1'b0, 3'd2, 64'd0);
                    bus_run;
                    ok = r_done[3] && !r_err[1] && !r_err[3] && (r_rd[1][63:32] === ww) && (r_rd[3][63:32] === ~ww);
                end
                chkd(C_A1_RAW, ok, a, wq);
            end
        end
    endtask

    reg [31:0] mp_a [0:31];
    reg [63:0] mp_v [0:31];
    reg [63:0] mp_x [0:31];
    task automatic a1_map;                               // address decoding over the whole window and above it
        integer i, j, k; reg [31:0] a; reg [63:0] v; reg ok;
        begin
            set_region(0, WINB);
            for (k = 0; k < 6; k = k + 1) begin
                sl_clear;
                for (i = 0; i < 24; i = i + 1) begin
                    case (i % 6)
                        0: a = beat_addr(i + k * 7919, 0);
                        1: a = beat_addr(WINB - 1 - i - k * 31, 24);
                        2: a = beat_addr(rr(WINB), 8 * rr(4));
                        3: a = beat_addr(1 << (i % 17), 8 * rr(4));
                        4: a = beat_addr(rr(WINB), 8 * rr(4));
                        default: a = beat_addr(rr(WINB), 8 * rr(4));
                    endcase
                    v = jw(0); mp_a[i] = a; mp_v[i] = v;
                    sl_single(a, 1'b1, 3'd3, v);
                end
                bus_run;
                sl_clear; for (i = 0; i < 24; i = i + 1) sl_single(mp_a[i], 1'b0, 3'd3, 64'd0);
                bus_run;
                ok = 1'b1;
                for (i = 0; i < 24; i = i + 1) begin
                    mp_x[i] = mp_v[i];
                    for (j = i + 1; j < 24; j = j + 1) if (mp_a[j] == mp_a[i]) mp_x[i] = mp_v[j];      // last writer wins
                    if (!(r_done[i] && !r_err[i] && (r_rd[i] === mp_x[i]))) ok = 1'b0;
                end
                chkd(C_A1_MAP, ok, mp_a[0], mp_x[0]);
            end
            // beyond the window: the DDR model drops writes and returns zero; the native address must still be {beat, 3'b000} (observer)
            sl_clear;
            sl_single(32'h0060_0000, 1'b1, 3'd3, 64'h1111_2222_3333_4444); sl_single(32'h0060_0000, 1'b0, 3'd3, 64'd0);
            sl_single(32'h1000_0040, 1'b1, 3'd3, 64'h5555_6666_7777_8888); sl_single(32'h1000_0040, 1'b0, 3'd3, 64'd0);
            sl_single(32'h2000_0108, 1'b0, 3'd2, 64'd0); sl_single(32'h3000_0FE0, 1'b0, 3'd3, 64'd0);
            sl_single(32'h4000_0020, 1'b1, 3'd3, 64'h0123_4567_89AB_CDEF); sl_single(32'h4000_0020, 1'b0, 3'd3, 64'd0);
            sl_single(32'h7FFF_FFE0, 1'b0, 3'd3, 64'd0); sl_single(32'h7FFF_FFFC, 1'b0, 3'd2, 64'd0);
            bus_run;
            chkd(C_A1_MAP, r_done[9] && !r_err[1] && !r_err[3] && !r_err[5] && !r_err[7] && !r_err[9] && (r_rd[1] === 64'd0) && (r_rd[3] === 64'd0) && (r_rd[7] === 64'd0), r_rd[1], r_rd[3]);
            // bit 31 is dropped (INTERFACE.md 4.8): 0x8000_xxxx aliases 0x0000_xxxx
            sl_clear; v = jw(0);
            sl_single(32'h0000_0100, 1'b1, 3'd3, v); sl_single(32'h8000_0100, 1'b0, 3'd3, 64'd0); sl_single(32'h8000_0108, 1'b1, 3'd3, ~v); sl_single(32'h0000_0108, 1'b0, 3'd3, 64'd0);
            bus_run;
            chkd(C_A1_ALIAS, r_done[3] && !r_err[1] && !r_err[3] && (r_rd[1] === v) && (r_rd[3] === ~v), r_rd[1], v);
        end
    endtask

    task automatic a1_foreign(input integer ncase);       // transfers of another slave (hsel = 0) must not change anything and must be answered by nobody
        integer c; reg [31:0] a; reg [63:0] v; reg ok;
        begin
            for (c = 0; c < ncase; c = c + 1) begin
                a = pick_addr(3'd3); v = jw(0);
                sl_clear; sl_single(a, 1'b1, 3'd3, v);
                sl_add(2'b10, 1'b0, a, 1'b1, 3'd3, 3'd3, ~v); sl_add(2'b11, 1'b0, a + 8, 1'b1, 3'd3, 3'd3, ~v); sl_add(2'b11, 1'b0, a + 16, 1'b1, 3'd3, 3'd3, ~v);
                sl_add(2'b10, 1'b0, a, 1'b0, 3'd3, 3'd0, 64'd0); sl_idle(rr(2));
                sl_add(2'b10, 1'b0, a, 1'b1, 3'd2, 3'd0, ~v);
                sl_single(a, 1'b0, 3'd3, 64'd0);
                bus_run;
                ok = r_done[ns - 1] && !r_err[ns - 1] && (r_rd[ns - 1] === v);
                chkd(C_A1_FOR, ok, r_rd[ns - 1], v);
            end
        end
    endtask

    task automatic grp_A1;
        integer i, j, m, n0, e_before; reg [2:0] hb;
        begin
            cur_grp = 0; obs_strict = 1'b1; obs_filter_cpu = 1'b0; allow_err = 1'b0; err_native_ok = 1'b0; wait_lim = 600;
            model_default; set_region(0, WINB); pool_init;
            a1_lane(scl(10));
            for (j = 0; j < 8; j = j + 1) for (i = 0; i < 2; i = i + 1) begin           // every HBURST, word and dword beats
                for (m = 0; m < scl(3); m = m + 1) begin
                    a1_burst_case(j[2:0], i ? 3'd3 : 3'd2, 1 + rr(16), (m == 0) ? 0 : 35);
                    sl_clear; sl_idle(rr(2) * rr(5)); bus_run;
                end
            end
            for (m = 0; m < scl(40); m = m + 1) begin
                e_before = n_errors;
                rand_batch(24, 50, 8, 60, 20); chk(C_A1_MODE, n_errors == e_before);
            end
            a1_raw(scl(60));
            for (m = 0; m < scl(30); m = m + 1) begin                                    // random model timing and write skew modes
                e_before = n_errors; model_rand;
                rand_batch(16, 55, 6, 30, 25); chk(C_A1_MODE, n_errors == e_before);
            end
            model_default;
            // zero idle cycles: dense back-to-back transfers, no gaps, no foreign slots
            for (m = 0; m < scl(10); m = m + 1) begin
                e_before = n_errors; rand_batch(40, 45, 0, 0, 30); chk(C_A1_MODE, n_errors == e_before);
            end
            a1_map; a1_foreign(scl(30));
            // hot spot: same few beats, many partial updates (byte enables), then everything is audited
            for (m = 0; m < scl(8); m = m + 1) rand_batch(30, 60, 4, 6, 10);
            quiesce(400);
            audit(0, WINB);
            count_check;
        end
    endtask

    // ------------------------------------------------------------------ A2 errors: byte/halfword/larger/misaligned -> two-cycle ERROR, no DDR access
    task automatic grp_A2;
        integer pol, wr, sz, ao, nxt, kb, i, nleg, c0, hb, nbt, n, step, bs; reg [31:0] kaddr, a_ill, a_ill2, a; reg [63:0] kv, wv; reg legal_c, ok;
        integer i0, i1, b0;
        begin
            cur_grp = 1; obs_strict = 1'b1; obs_filter_cpu = 1'b0; allow_err = 1'b0; err_native_ok = 1'b0; wait_lim = 600;
            model_default; set_region(0, 4096); pool_init; bfm_pol = 0;
            kb = 64 + rr(100); kaddr = beat_addr(kb, 0); kv = jw(0); acc1(kaddr, 1'b1, 3'd3, kv); acc1(kaddr + 8, 1'b1, 3'd3, ~kv);
            for (pol = 0; pol < 2; pol = pol + 1) begin
                bfm_pol = pol;
                for (wr = 0; wr < 2; wr = wr + 1) for (sz = 0; sz < 8; sz = sz + 1) begin
                    quiesce(60); c0 = ddr.n_wr_cmd + ddr.n_rd_cmd; nleg = 0;
                    for (ao = 0; ao < 8; ao = ao + 1) begin
                        legal_c = legal_xfer(ao, sz[2:0]);
                        if (!legal_c) for (nxt = 0; nxt < 5; nxt = nxt + 1) begin
                            sl_clear; sl_idle(rr(3));
                            a_ill = beat_addr(hot[rr(64)] % 4096, 8 * rr(4)) | ao;
                            i0 = ns; sl_add(2'b10, 1'b1, a_ill, wr[0], sz[2:0], 3'd0, jw(0));
                            i1 = ns;
                            case (nxt)
                                0: begin sl_single(kaddr, 1'b0, 3'd3, 64'd0); nleg = nleg + 1; end
                                1: begin wv = jw(0); sl_single(kaddr + 16, 1'b1, 3'd3, wv); nleg = nleg + 1; end
                                2: begin a_ill2 = beat_addr(rr(4096), 8 * rr(4)) | ((ao + 1) & 7); sl_add(2'b10, 1'b1, a_ill2, rr(2), (sz < 4) ? ((rr(2)) ? 3'd0 : 3'd1) : 3'd5, 3'd0, jw(0)); end
                                3: sl_idle(1 + rr(2));
                                default: begin sl_foreign(1); i1 = ns; sl_single(kaddr + 8, 1'b0, 3'd3, 64'd0); nleg = nleg + 1; end
                            endcase
                            bus_run;
                            chkd(C_A2_ERR, r_done[i0] && r_err[i0], ao, sz);
                            case (nxt)
                                0: chkd(C_A2_NEXT, r_done[i1] && !r_err[i1] && (r_rd[i1] === kv), r_rd[i1], kv);
                                1: chkd(C_A2_NEXT, r_done[i1] && !r_err[i1], i1, 0);
                                2: chkd(C_A2_NEXT, r_done[i1] && r_err[i1], i1, 0);
                                3: chkd(C_A2_NEXT, r_done[i0], i0, 0);
                                default: chkd(C_A2_NEXT, r_done[i1] && !r_err[i1] && (r_rd[i1] === ~kv), r_rd[i1], ~kv);
                            endcase
                        end
                    end
                    ccy(80);
                    chkd(C_A2_NODDR, (ddr.n_wr_cmd + ddr.n_rd_cmd) - c0 == nleg, (ddr.n_wr_cmd + ddr.n_rd_cmd) - c0, nleg);
                end
                // bursts whose every beat is illegal (byte/halfword beats): every beat gets its own two-cycle ERROR
                for (hb = 0; hb < 8; hb = hb + 1) for (bs = 0; bs < 2; bs = bs + 1) if (!(hb == 2 || hb == 4 || hb == 6)) begin
                    sl_clear; sl_idle(rr(2));
                    a = (beat_addr(rr(4096), 0) + rr(16)) & 32'hFFFF_FDFF; step = (bs == 0) ? 1 : 2;
                    n = (hb == 0) ? 1 : ((hb == 1) ? 1 + rr(7) : ((hb < 4) ? 4 : ((hb < 6) ? 8 : 16)));
                    if (n > 16) n = 16;
                    b0 = ns;
                    for (i = 0; i < n; i = i + 1) sl_add(i == 0 ? 2'b10 : 2'b11, 1'b1, a + i * step, rr(2), bs, hb[2:0], jw(0));
                    sl_idle(2); sl_single(kaddr, 1'b0, 3'd3, 64'd0);
                    bus_run;
                    ok = 1'b1; for (i = 0; i < n; i = i + 1) if (!(r_done[b0 + i] && r_err[b0 + i])) ok = 1'b0;
                    chkd(C_A2_BURST, ok && r_done[ns - 1] && !r_err[ns - 1] && (r_rd[ns - 1] === kv), n, hb);
                end
            end
            bfm_pol = 0;
            quiesce(300); audit(0, 4096 + 256); audit(WINB - 4, 4); count_check;
        end
    endtask

    // ------------------------------------------------------------------ A3 timeout (TIMEOUT = 1024 hclk cycles, fail-fast, recovery)
    task automatic grp_A3;
        reg [31:0] A, P, W, Q; reg [63:0] dA, dP, vW, pdx; integer c0r, c0w, i, d, nt, kind, dr, dw, lat; reg ok;
        begin
            cur_grp = 2; obs_strict = 1'b1; obs_filter_cpu = 1'b0; allow_err = 1'b0; err_native_ok = 1'b0; wait_lim = TMO_H + 200; bfm_pol = 0;
            model_default; set_region(0, 4096); pool_init;
            A = beat_addr(100, 8); dA = jw(0); P = beat_addr(200, 16); dP = jw(0); W = beat_addr(300, 0); Q = beat_addr(400, 24);
            acc1(A, 1'b1, 3'd3, dA); acc1(P, 1'b1, 3'd3, dP); acc1(W, 1'b1, 3'd3, 64'h0123_4567_89AB_CDEF); acc1(Q, 1'b1, 3'd3, ~dP);
            probe_init;
            quiesce(200);
            // ---- T1: read while the DDR accepts no command
            for (kind = 0; kind < 2; kind = kind + 1) begin
                c0r = ddr.n_rd_cmd; c0w = ddr.n_wr_cmd;
                allow_err = 1'b1; ddr.stall_all = 1'b1;
                if (kind == 0) acc1(A, 1'b0, 3'd3, 64'd0); else begin vW = jw(0); acc1(W, 1'b1, 3'd3, vW); end
                chkd(C_A3_TMO, r_done[0] && r_err[0], kind, r_wait[0]);
                chkd(C_A3_LAT, r_wait[0] >= TMO_H - 24 && r_wait[0] <= TMO_H + 96, r_wait[0], TMO_H);
                if (kind == 0) $display("TB_P10_AHB64: INFO timeout read: ERROR starts %0d hclk cycles after the address phase (TIMEOUT=%0d), hper=%0d cper=%0d", r_wait[0], TMO_H, hper, cper);
                else           $display("TB_P10_AHB64: INFO timeout write: ERROR starts %0d hclk cycles after the address phase (TIMEOUT=%0d), hper=%0d cper=%0d", r_wait[0], TMO_H, hper, cper);
                for (i = 0; i < 6; i = i + 1) begin                              // fail-fast: reads and writes get an ERROR quickly and never reach the DDR
                    if (i % 2 == 0) acc1(P, 1'b0, 3'd3, 64'd0); else acc1(Q, 1'b1, 3'd3, jw(0));
                    chkd(C_A3_FAST, r_done[0] && r_err[0] && r_wait[0] <= 40, r_wait[0], i);
                end
                ddr.stall_all = 1'b0;
                probe_ok(kind, 400, nt, ok, pdx);
                chkd(C_A3_REC, ok, nt, 0);
                chkd(C_A3_STALE, ok && (r_rd[0] === pdx), r_rd[0], pdx);                // the late response of the timed-out read must not leak into a later access
                acc1(Q, 1'b0, 3'd3, 64'd0); chkd(C_A3_STALE, r_done[0] && !r_err[0] && (r_rd[0] === ~dP), r_rd[0], ~dP);
                allow_err = 1'b0;
                quiesce(300);
                dr = ddr.n_rd_cmd - c0r; dw = ddr.n_wr_cmd - c0w;
                chkd(C_A3_NOREPL, (kind == 0) ? (dr >= 2 && dr <= 3 && dw == 0) : (dw >= 0 && dw <= 1 && dr >= 1 && dr <= 2), dr, dw);   // timed-out access + probes only
                $display("TB_P10_AHB64: INFO timeout %0s: after release the DDR saw %0d read and %0d write commands", (kind == 0) ? "read" : "write", dr, dw);
                pw_reconcile;
                acc1(W, 1'b0, 3'd3, 64'd0);                                       // the shadow was re-synchronised: monitor compares this read with the reconciled state
            end
            // ---- T2: DDR accepts the command but never returns read data (drop_reads): lock-out until a reset of the DDR side
            allow_err = 1'b1; err_native_ok = 1'b0;
            ddr.drop_reads = 1'b1; acc1(A, 1'b0, 3'd3, 64'd0);
            chkd(C_A3_TMO, r_done[0] && r_err[0], 2, r_wait[0]);
            chkd(C_A3_LAT, r_wait[0] >= TMO_H - 24 && r_wait[0] <= TMO_H + 96, r_wait[0], TMO_H);
            for (i = 0; i < 4; i = i + 1) begin acc1(P, 1'b0, 3'd3, 64'd0); chkd(C_A3_FAST, r_done[0] && (r_err[0] ? (r_wait[0] <= 40) : (r_rd[0] === dP)), r_wait[0], i); end
            ddr.drop_reads = 1'b0;
            hcy(300);
            acc1(P, 1'b0, 3'd3, 64'd0);
            $display("TB_P10_AHB64: INFO drop_reads lock-out: after releasing drop_reads the next access %0s", (r_done[0] && r_err[0]) ? "still gets ERROR (lock-out persists until reset)" : "completed OKAY");
            err_native_ok = 1'b1;
            drst_set(1'b0); ccy(24); drst_set(1'b1); ccy(80);
            probe_ok(5, 200, nt, ok, pdx);
            chkd(C_A3_DROP, ok && (r_rd[0] === pdx), nt, 0);
            allow_err = 1'b0; err_native_ok = 1'b0;
            acc1(A, 1'b0, 3'd3, 64'd0); acc1(Q, 1'b0, 3'd3, 64'd0);
            quiesce(300); pw_reconcile;
            // ---- T3: late but legal DDR answers are not timed out (premature timeout check): DDR stalled for D hclk cycles
            for (kind = 0; kind < 2; kind = kind + 1) for (i = 0; i < 3; i = i + 1) begin
                d = (i == 0) ? 60 : ((i == 1) ? 500 : 960);
                ddr.stall_all = 1'b1; vW = jw(0);
                fork
                    begin
                        if (kind == 0) acc1(P, 1'b0, 3'd3, 64'd0); else acc1(W, 1'b1, 3'd3, vW);
                    end
                    begin hcy(d); ddr.stall_all = 1'b0; end
                join
                chkd(C_A3_NOPRE, r_done[0] && !r_err[0], d, r_wait[0]);
                if (kind == 0) chkd(C_A3_NOPRE, r_rd[0] === dP, r_rd[0], dP);
                quiesce(100);
            end
            allow_err = 1'b0;
            quiesce(300); audit(0, 4096); audit(PB0, 256);
            a3_boundary; a3_longidle;
            quiesce(300); audit(0, 4096); audit(PB0, 256); count_resync;
        end
    endtask
    // the DDR answers exactly around the timeout: either the access completes with the right data or it fails; in both cases nothing stale may reach a later access
    task automatic a3_boundary;
        integer kind, d, nt, i, step; reg [31:0] pa, W; reg [63:0] pdt, vW, pdx; reg ok; integer nok, nerr;
        begin
            nok = 0; nerr = 0; step = (cfg_scale >= 100) ? 1 : 4;
            W = beat_addr(300, 0);
            for (kind = 0; kind < 2; kind = kind + 1) for (d = 1000; d <= 1044; d = d + step) begin
                ctx0 = 300 + kind; ctx1 = d;
                i = PB0 + ((d * 3 + kind) % 120); pa = beat_addr(i, 8); pdt = pb_data(i); vW = jw(0);
                allow_err = 1'b1; err_native_ok = 1'b0; wait_lim = TMO_H + 200;
                ddr.stall_all = 1'b1;
                fork
                    begin if (kind == 0) acc1(pa, 1'b0, 3'd3, 64'd0); else acc1(W, 1'b1, 3'd3, vW); end
                    begin hcy(d); ddr.stall_all = 1'b0; end
                join
                if (r_done[0] && !r_err[0]) begin
                    nok = nok + 1;
                    if (kind == 0) chkd(C_A3_NOPRE, r_rd[0] === pdt, r_rd[0], pdt);
                end else begin
                    nerr = nerr + 1;
                    probe_ok(d + kind, 400, nt, ok, pdx);
                    chkd(C_A3_REC, ok, nt, d);
                    chkd(C_A3_STALE, ok && (r_rd[0] === pdx), r_rd[0], pdx);
                end
                allow_err = 1'b0;
                quiesce(300); pw_reconcile;
                acc1(pa, 1'b0, 3'd3, 64'd0); chkd(C_A3_STALE, r_done[0] && !r_err[0] && (r_rd[0] === pdt), r_rd[0], pdt);
            end
            $display("TB_P10_AHB64: INFO timeout boundary sweep: %0d accesses completed OKAY, %0d got the timeout ERROR (DDR answer delayed 1000..1044 hclk cycles)", nok, nerr);
        end
    endtask
    // a long idle time must not leave the timeout machinery armed
    task automatic a3_longidle;
        integer g, k; reg [31:0] pa; reg [63:0] pdt;
        begin
            allow_err = 1'b0; err_native_ok = 1'b0; wait_lim = TMO_H + 200;
            for (g = 0; g < 4; g = g + 1) begin
                k = (g == 0) ? 1100 : ((g == 1) ? 2600 : ((g == 2) ? 4300 : 9000));
                pa = beat_addr(PB0 + 5 + g, 8); pdt = pb_data(PB0 + 5 + g);
                hcy(k); acc1(pa, 1'b0, 3'd3, 64'd0); chkd(C_A3_NOPRE, r_done[0] && !r_err[0] && (r_rd[0] === pdt), r_rd[0], pdt);
                hcy(k); acc1(beat_addr(300, 8), 1'b1, 3'd3, jw(0)); chkd(C_A3_NOPRE, r_done[0] && !r_err[0], k, 0);
                ccy(k); acc1(pa, 1'b0, 3'd3, 64'd0); chkd(C_A3_NOPRE, r_done[0] && !r_err[0] && (r_rd[0] === pdt), r_rd[0], pdt);
            end
        end
    endtask
    task automatic count_resync;                        // after resets / timeouts the observer totals are re-based on the model counters
        begin obs_wcmd = ddr.n_wr_cmd; obs_rcmd = ddr.n_rd_cmd; obs_oob = ddr.n_oob; end
    endtask

    // ------------------------------------------------------------------ A5 resets: hresetn / rst_n / both at every phase of an access
    reg rst_arm, rst_busy, rst_fired, rst_abort;
    integer rst_evt, rst_dly, rst_w, rst_dom, rst_base;
    initial begin rst_arm = 1'b0; rst_busy = 1'b0; rst_fired = 1'b0; rst_abort = 1'b0; rst_evt = 0; rst_dly = 0; rst_w = 1; rst_dom = 1; rst_base = 0; end
    initial begin : injector
        wait (cfg_done);
        forever begin
            wait (rst_arm === 1'b1);
            rst_busy = 1'b1; rst_fired = 1'b0;
            case (rst_evt)
                0: wait (ev_acc  > rst_base || rst_abort);
                1: wait (ev_cmd  > rst_base || rst_abort);
                2: wait (ev_wdat > rst_base || rst_abort);
                3: wait (ev_rdv  > rst_base || rst_abort);
                default: wait (ev_hrdy > rst_base || rst_abort);
            endcase
            if (!rst_abort) begin
                if (rst_evt == 0 || rst_evt == 4) repeat (rst_dly) @(posedge hclk); else repeat (rst_dly) @(posedge clk);
                case (rst_dom)
                    1: begin @(posedge hclk); #(SKEW); hresetn_m = 1'b0; repeat (rst_w) @(posedge hclk); #(SKEW); hresetn_m = 1'b1; end
                    2: begin @(posedge clk);  #(SKEW); rst_n_m  = 1'b0; repeat (rst_w) @(posedge clk);  #(SKEW); rst_n_m  = 1'b1; end
                    default: begin
                        @(posedge hclk); #(SKEW); hresetn_m = 1'b0; @(posedge clk); #(SKEW); rst_n_m = 1'b0;
                        repeat (rst_w) @(posedge hclk); #(SKEW); hresetn_m = 1'b1; @(posedge clk); #(SKEW); rst_n_m = 1'b1;
                    end
                endcase
                rst_fired = 1'b1;
            end
            rst_arm = 1'b0; rst_busy = 1'b0;
        end
    end

    integer a5_cases, a5_fired;
    task automatic a5_case(input integer kind, input integer dom, input integer evt, input integer dly, input integer w, input integer slow);
        reg [31:0] A, B, Q; reg [63:0] dA, dB, dQ, nv, nv2, pdx; integer tries, e0, e1, e2, i, nb_i; reg ok;
        begin
            ctx0 = kind; ctx1 = dom; ctx2 = evt; ctx3 = dly; ctx4 = w; ctx5 = slow;
            A = beat_addr(600 + rr(2000), 8 * rr(4));  B = beat_addr(3000 + rr(1000), 8 * rr(4));
            Q = beat_addr(7000 + rr(1000), 8 * rr(4));
            dA = jw(0); dB = jw(0); dQ = jw(0); nv = jw(0); nv2 = jw(0);
            allow_err = 1'b0; err_native_ok = 1'b0; bfm_pol = rr(2);
            ddr.lat_min = slow ? 30 : 9; ddr.lat_max = slow ? 60 : 21;
            sl_clear; sl_single(A, 1'b1, 3'd3, dA); sl_single(B, 1'b1, 3'd3, dB); sl_single(Q, 1'b1, 3'd3, dQ); bus_run;
            quiesce(150);
            case (evt) 0: rst_base = ev_acc; 1: rst_base = ev_cmd; 2: rst_base = ev_wdat; 3: rst_base = ev_rdv; default: rst_base = ev_hrdy; endcase
            rst_evt = evt; rst_dly = dly; rst_w = w; rst_dom = dom; rst_abort = 1'b0; rst_fired = 1'b0; rst_arm = 1'b1;
            allow_err = 1'b1; err_native_ok = 1'b1;
            sl_clear; sl_idle(rr(2));
            case (kind)
                0: sl_single(A, 1'b1, 3'd3, nv);                                            // write in flight
                1: sl_single(B, 1'b0, 3'd3, 64'd0);                                         // read in flight
                2: begin sl_single(A, 1'b1, 3'd2, {32'd0, nv[31:0]}); sl_single(B, 1'b0, 3'd3, 64'd0); end   // word write then read, pipelined
                3: begin sl_single(B, 1'b0, 3'd2, 64'd0); sl_single(A, 1'b1, 3'd3, nv); end                   // read then dword write
                4: sl_burst(A, 1'b0, 3'd3, 3'd5, 8, 0, jw(0), nb_i);                                          // INCR8 read burst
                default: sl_burst(A, 1'b1, 3'd3, 3'd5, 8, 0, nv, nb_i);                                       // INCR8 dword write burst
            endcase
            bus_run;
            i = 0; while (rst_busy && i < 3000) begin hcy(1); i = i + 1; end
            if (rst_busy) begin rst_abort = 1'b1; hcy(3); end
            a5_cases = a5_cases + 1; if (rst_fired) a5_fired = a5_fired + 1;
            hcy(2); ccy(2);
            // recovery: the first OKAY read must return its own data (a stale response would carry B or A)
            probe_ok(rr(128), 80, tries, ok, pdx);
            chkd(C_A5_REC, ok, tries, dom);
            chkd(C_A5_STALE, ok && (r_rd[0] === pdx), r_rd[0], pdx);
            allow_err = 1'b0; err_native_ok = 1'b0;
            e1 = n_errors; ccy(160); hcy(10);
            chkd(C_A5_QUIET, n_errors == e1, n_errors, e1);                                   // a late replay would raise OBS.no_unexpected_cmd
            eq_norm; if (eq_live_pending(0) != 0 && chk_fail[C_OBS_DRAIN] < 2) dump_eq; chkd(C_OBS_DRAIN, eq_live_pending(0) == 0, eq_live_pending(0), eq_tail);
            pw_reconcile;
            e2 = n_errors;
            acc1(A, 1'b0, 3'd3, 64'd0);                                                       // monitor: read compared with the reconciled shadow
            acc1(A, 1'b1, 3'd3, nv2); acc1(A, 1'b0, 3'd3, 64'd0);
            chkd(C_A5_USE, r_done[0] && !r_err[0] && (r_rd[0] === nv2), r_rd[0], nv2);
            acc1(B, 1'b0, 3'd3, 64'd0);
            acc1(Q, 1'b0, 3'd3, 64'd0); chkd(C_A5_STALE, r_done[0] && !r_err[0] && (r_rd[0] === dQ), r_rd[0], dQ);
            rand_batch(8, 50, 0, 4, 0);
            chkd(C_A5_USE, n_errors == e2, n_errors, e2);
            ddr.lat_min = 9; ddr.lat_max = 21; bfm_pol = 0;
        end
    endtask

    // an access whose address phase is driven in the very first cycle after the reset is released
    task automatic a5_first_cycle(input integer dom, input integer kind, input integer w);
        reg [31:0] A; reg [63:0] dA, nv, pdx; integer tries, e1; reg ok;
        begin
            ctx0 = 400 + kind; ctx1 = dom; ctx2 = 0; ctx3 = 0; ctx4 = w; ctx5 = 0;
            A = beat_addr(600 + rr(2000), 8 * rr(4)); dA = jw(0); nv = jw(0);
            allow_err = 1'b0; err_native_ok = 1'b0; bfm_pol = 0; ddr.lat_min = 9; ddr.lat_max = 21;
            acc1(A, 1'b1, 3'd3, dA); quiesce(120);
            allow_err = 1'b1; err_native_ok = 1'b1;
            case (dom)
                1: begin hrst_set(1'b0); hcy(w); @(posedge hclk); #(SKEW); hresetn_m = 1'b1; end
                2: begin drst_set(1'b0); ccy(w); @(posedge clk); #(SKEW); rst_n_m = 1'b1; end
                default: begin hrst_set(1'b0); drst_set(1'b0); hcy(w); @(posedge hclk); #(SKEW); hresetn_m = 1'b1; @(posedge clk); #(SKEW); rst_n_m = 1'b1; end
            endcase
            bfm_nowait = (dom == 1);                        // the AHB master starts in the first cycle after hresetn is released
            sl_clear;
            if (kind == 0) sl_single(A, 1'b0, 3'd3, 64'd0); else sl_single(A, 1'b1, 3'd3, nv);
            bus_run;
            probe_ok(rr(128), 80, tries, ok, pdx);
            chkd(C_A5_REC, ok, tries, 300 + dom);
            allow_err = 1'b0; err_native_ok = 1'b0;
            e1 = n_errors; ccy(160); hcy(10);
            chkd(C_A5_QUIET, n_errors == e1, n_errors, e1);
            eq_norm; if (eq_live_pending(0) != 0 && chk_fail[C_OBS_DRAIN] < 2) dump_eq; chkd(C_OBS_DRAIN, eq_live_pending(0) == 0, eq_live_pending(0), eq_tail);
            pw_reconcile;
            acc1(A, 1'b1, 3'd3, ~nv); acc1(A, 1'b0, 3'd3, 64'd0);
            chkd(C_A5_USE, r_done[0] && !r_err[0] && (r_rd[0] === ~nv), r_rd[0], ~nv);
        end
    endtask
    // a second reset while the bridge is still recovering from the first one (reset during the stretch / quiet window)
    task automatic a5_double(input integer dom1, input integer dom2, input integer d1, input integer d2, input integer w2);
        reg [31:0] A; reg [63:0] dA, nv, pdx; integer tries, e1; reg ok;
        begin
            ctx0 = 100; ctx1 = dom1; ctx2 = dom2; ctx3 = d1; ctx4 = d2; ctx5 = w2;
            A = beat_addr(600 + rr(2000), 8 * rr(4)); dA = jw(0); nv = jw(0);
            allow_err = 1'b0; err_native_ok = 1'b0; bfm_pol = 0; ddr.lat_min = 9; ddr.lat_max = 21;
            acc1(A, 1'b1, 3'd3, dA); quiesce(120);
            rst_base = ev_acc; rst_evt = 0; rst_dly = d1; rst_w = 3; rst_dom = dom1; rst_abort = 1'b0; rst_fired = 1'b0; rst_arm = 1'b1;
            allow_err = 1'b1; err_native_ok = 1'b1;
            sl_clear; sl_single(A, 1'b1, 3'd3, nv); bus_run;
            i_wait_inj;
            rst_base = ev_acc; rst_evt = 0; rst_dly = d2; rst_w = w2; rst_dom = dom2; rst_abort = 1'b0; rst_fired = 1'b0; rst_arm = 1'b1;
            probe_ok(rr(128), 120, tries, ok, pdx);
            i_wait_inj;
            chkd(C_A5_REC, ok, tries, 100 + dom2);
            probe_ok(rr(128), 120, tries, ok, pdx);
            chkd(C_A5_REC, ok, tries, 200 + dom2);
            allow_err = 1'b0; err_native_ok = 1'b0;
            e1 = n_errors; ccy(160); hcy(10);
            chkd(C_A5_QUIET, n_errors == e1, n_errors, e1);
            eq_norm; if (eq_live_pending(0) != 0 && chk_fail[C_OBS_DRAIN] < 2) dump_eq; chkd(C_OBS_DRAIN, eq_live_pending(0) == 0, eq_live_pending(0), eq_tail);
            pw_reconcile;
            acc1(A, 1'b0, 3'd3, 64'd0); acc1(A, 1'b1, 3'd3, ~nv); acc1(A, 1'b0, 3'd3, 64'd0);
            chkd(C_A5_USE, r_done[0] && !r_err[0] && (r_rd[0] === ~nv), r_rd[0], ~nv);
        end
    endtask
    task automatic i_wait_inj;
        integer i;
        begin
            i = 0; while (rst_busy && i < 3000) begin hcy(1); i = i + 1; end
            if (rst_busy) begin rst_abort = 1'b1; hcy(3); end
        end
    endtask
    task automatic a5_ddr_reset_err;                       // an access while the DDR side is in reset: ERROR (INTERFACE.md 4.7)
        reg [31:0] P; reg [63:0] dP, pdx; integer i, nt; reg ok;
        begin
            P = beat_addr(5200 + rr(500), 8); dP = jw(0);
            allow_err = 1'b0; acc1(P, 1'b1, 3'd3, dP); quiesce(100);
            allow_err = 1'b1; err_native_ok = 1'b0;
            drst_set(1'b0); hcy(12);
            for (i = 0; i < 4; i = i + 1) begin
                if (i % 2 == 0) acc1(P, 1'b0, 3'd3, 64'd0); else acc1(P + 16, 1'b1, 3'd3, jw(0));
                chkd(C_A5_ERRDDR, r_done[0] && r_err[0] && r_wait[0] <= 80, r_wait[0], i);
            end
            drst_set(1'b1); hcy(2);
            probe_ok(11, 120, nt, ok, pdx); chkd(C_A5_REC, ok, nt, 99);
            allow_err = 1'b0; ccy(100); eq_norm; pw_reconcile;
        end
    endtask

    task automatic a5_stream;                              // CPU stream with an rst_n pulse in the middle: no hang, every access completes, OKAY data correct
        integer i, e0, nt; reg ok; reg [31:0] P; reg [63:0] dP, pdx;
        begin
            P = beat_addr(5300, 0); dP = jw(0); allow_err = 1'b0; acc1(P, 1'b1, 3'd3, dP); quiesce(100);
            allow_err = 1'b1; err_native_ok = 1'b1; wait_lim = TMO_H + 200;
            rst_base = ev_cmd; rst_evt = 1; rst_dly = 4; rst_w = 40; rst_dom = 2; rst_abort = 1'b0; rst_fired = 1'b0; rst_arm = 1'b1;
            sl_clear;
            for (i = 0; i < 40; i = i + 1) begin sl_single(beat_addr(PB0 + 128 + ((i * 5) % 128), 8), 1'b0, 3'd3, 64'd0); sl_idle(rr(3)); end
            bus_run;
            i = 0; while (rst_busy && i < 3000) begin hcy(1); i = i + 1; end
            if (rst_busy) begin rst_abort = 1'b1; hcy(3); end
            chkd(C_A5_ERRDDR, !hang_flag, i, 0);
            probe_ok(13, 200, nt, ok, pdx); chkd(C_A5_REC, ok, nt, 98);
            allow_err = 1'b0; err_native_ok = 1'b0; ccy(150); eq_norm; pw_reconcile;
        end
    endtask

    task automatic grp_A5;
        integer kind, dom, evt, dly, w, slow, stride, n;
        begin
            cur_grp = 4; obs_strict = 1'b1; obs_filter_cpu = 1'b0; allow_err = 1'b0; err_native_ok = 1'b0; wait_lim = TMO_H + 200; bfm_pol = 0;
            model_default; set_region(0, 8192); pool_init; a5_cases = 0; a5_fired = 0; probe_init;
            stride = (cfg_scale >= 100) ? 1 : ((cfg_scale >= 40) ? 2 : 5);
            // reset N hclk cycles after the address phase: every phase of the access, every domain combination
            for (dom = 1; dom <= 3; dom = dom + 1) for (kind = 0; kind < 4; kind = kind + 1)
                for (dly = (kind % stride); dly <= 44; dly = dly + stride) begin
                    case ((dly + kind) % 5) 0: w = 1; 1: w = 2; 2: w = (dom == 2) ? 4 : 5; 3: w = (dom == 2) ? 20 : 12; default: w = (dom == 2) ? 60 : 40; endcase
                    a5_case(kind, dom, 0, dly, w, (dly / 3 + kind) % 3 == 0);
                end
            // reset around DDR-side events: command accepted, write data accepted, read data returned, read completed
            for (dom = 1; dom <= 3; dom = dom + 1) for (evt = 1; evt <= 4; evt = evt + 1) for (kind = 0; kind < 4; kind = kind + 1)
                for (dly = 0; dly < 5; dly = dly + stride) begin
                    w = (dly % 2) ? 3 : ((dom == 2) ? 20 : 8);
                    a5_case(kind, dom, evt, dly, w, (evt + dly + kind) % 2);
                end
            for (dom = 1; dom <= 3; dom = dom + 1) for (evt = 1; evt <= 3; evt = evt + 1) for (dly = 0; dly < 8; dly = dly + stride + 1)
                a5_double(dom, evt, (dly * 3) % 11, dly, (dly % 2) ? 2 : ((evt == 2) ? 20 : 6));
            for (dom = 1; dom <= 3; dom = dom + 1) for (kind = 4; kind <= 5; kind = kind + 1)
                for (dly = (dom % stride); dly <= 100; dly = dly + 3 * stride + 1)
                    a5_case(kind, dom, 0, dly, (dly % 3 == 0) ? 1 : ((dom == 2) ? 12 : 6), (dly / 4 + kind) % 3 == 0);
            for (dom = 1; dom <= 3; dom = dom + 1) for (kind = 0; kind < 2; kind = kind + 1) for (w = 1; w <= 5; w = w + 2)
                a5_first_cycle(dom, kind, w);
            a5_ddr_reset_err;
            a5_stream;
            quiesce(300); audit(0, 8192); audit(PB0, 256); count_resync;
            $display("TB_P10_AHB64: INFO resets: %0d reset cases, %0d fired inside the access (events: address phase +0..44 hclk, native command, write data, read data, completion)", a5_cases, a5_fired);
        end
    endtask

    // ------------------------------------------------------------------ A6 contention: VFB streaming + DMA saturating clients 2/3 + CPU accesses
    localparam integer VHT = 1650, VHA = 1280, VVA = 720, VVT = 724;
    integer vi_h, vi_v, vo_h, vo_v;
    reg vid_run, dma_run;
    integer dma_cnt, dma_rd_beats, dma_wr_beats;
    initial begin vi_h = 0; vi_v = 0; vo_h = 0; vo_v = 0; vid_run = 1'b0; dma_run = 1'b0; dma_cnt = 0; dma_rd_beats = 0; dma_wr_beats = 0; end
    initial begin wait (cfg_done); forever #13468 vin_clk  = ~vin_clk;  end     // 37.125 MHz: 720p30 camera pixel clock
    initial begin wait (cfg_done); forever #6734  vout_clk = ~vout_clk; end     // 74.25 MHz: 720p60 display pixel clock
    always @(posedge vin_clk) begin
        if (vid_run) begin
            vin_de   <= (vi_h < VHA) && (vi_v >= 1) && (vi_v <= VVA);
            vin_data <= vi_h[15:0] * 16'd3 + vi_v[15:0] * 16'd7;
            vin_vs_n <= !(vi_v == 0);
            if (vi_h == VHT - 1) begin vi_h <= 0; vi_v <= (vi_v == VVT - 1) ? 0 : vi_v + 1; end else vi_h <= vi_h + 1;
        end else begin vin_de <= 1'b0; vin_vs_n <= 1'b1; vi_h <= 0; vi_v <= 0; end
    end
    always @(posedge vout_clk) begin
        if (vid_run) begin
            vout_de   <= (vo_h < VHA) && (vo_v >= 1) && (vo_v <= VVA);
            vout_vs_n <= !(vo_v == 0);
            if (vo_h == VHT - 1) begin vo_h <= 0; vo_v <= (vo_v == VVT - 1) ? 0 : vo_v + 1; end else vo_h <= vo_h + 1;
        end else begin vout_de <= 1'b0; vout_vs_n <= 1'b1; vo_h <= 0; vo_v <= 0; end
    end
    always @(posedge clk) begin
        dma_start_valid <= 1'b0;
        dma_st_valid <= dma_run; dma_st_data <= {8{dma_cnt[31:0] ^ 32'hA5A5_0000}};
        if (dma_run) begin
            dma_cnt <= dma_cnt + 1;
            if (dma_cnt % 16 == 0 && !dma_ch2_busy) begin dma_start_valid <= 1'b1; dma_start_ch <= 1'b0; dma_start_idx <= 8'd0; end
            if (dma_cnt % 16 == 8 && !dma_ch3_busy) begin dma_start_valid <= 1'b1; dma_start_ch <= 1'b1; dma_start_idx <= 8'd1; end
        end
        if (dma_ld_valid && dma_ld_ready) dma_rd_beats <= dma_rd_beats + 1;
        if (dma_st_valid && dma_st_ready) dma_wr_beats <= dma_wr_beats + 1;
    end
    task automatic dma_load;
        begin
            @(posedge clk); #(SKEW); dma_desc_we = 1'b1; dma_desc_idx = 8'd0; dma_desc_data = {8'hFF, 8'b0000_0010, 16'd4096, 32'h003C_2000};   // read 128 KiB from the second slot gap
            @(posedge clk); #(SKEW); dma_desc_idx = 8'd1; dma_desc_data = {8'hFF, 8'b0000_0011, 16'd4096, 32'h005C_2000};                        // write 128 KiB into the third slot gap
            @(posedge clk); #(SKEW); dma_desc_we = 1'b0;
        end
    endtask
    integer a6_us;
    initial a6_us = 300;
    task automatic a6_collide(input integer kind, input integer n);       // CPU access issued right when a VFB read (kind 0) or write (kind 1) burst starts
        integer i, tmo; reg [31:0] a; reg [2:0] sz; reg wr;
        begin
            for (i = 0; i < n && !stop_req; i = i + 1) begin
                tmo = 0;
                while (!(vfb_cmd_en === 1'b1 && vfb_cmd == (kind ? 3'd0 : 3'd1)) && tmo < 4000) begin @(posedge clk); tmo = tmo + 1; end
                sz = rr(2) ? 3'd3 : 3'd2; wr = rr(2); a = pick_addr(sz);
                acc1(a, wr, sz, jw(0));
                ccy(rr(60));
            end
        end
    endtask
    integer a6_worst_r, a6_worst_w;
    task automatic grp_A6;
        integer i, mx_r, mx_w, bound, idle_r, vbad, li, n0, nloop; time t0;
        begin
            cur_grp = 5; obs_strict = 1'b1; obs_filter_cpu = 1'b1; allow_err = 1'b0; err_native_ok = 1'b0; wait_lim = 1000; bfm_pol = 0;
            model_default; set_region(57600, 7936 - 24); pool_init;
            dma_load;
            vfb_rst_n = 1'b1; vid_run = 1'b1; dma_run = 1'b1;
            hcy(100);
            a6_worst_r = 0; a6_worst_w = 0;
            nloop = 4;
            for (li = 0; li < nloop && !stop_req; li = li + 1) begin
                case (li)
                    0: begin ddr.lat_min = 9;  ddr.lat_max = 21; end       // default model latency
                    1: begin ddr.lat_min = 1;  ddr.lat_max = 1;  end
                    2: begin ddr.lat_min = 16; ddr.lat_max = 16; end       // Plan stage 2: model read latency 16 cycles
                    default: begin ddr.lat_min = 30; ddr.lat_max = 60; end
                endcase
                st_max[15] = 0; st_max[16] = 0; st_n[15] = 0; st_n[16] = 0; st_sum[15] = 0; st_sum[16] = 0; st_min[15] = 1 << 30; st_min[16] = 1 << 30;
                t0 = $time; n0 = xfer_total;
                while ($time < t0 + (a6_us / nloop + 1) * 64'd1000000 && !stop_req) rand_batch(12, 50, 0, 6, 15);
                a6_collide(0, 15); a6_collide(1, 15);
                quiesce(100);
                mx_r = st_max[15]; mx_w = st_max[16];
                if (mx_r > a6_worst_r) a6_worst_r = mx_r;
                if (mx_w > a6_worst_w) a6_worst_w = mx_w;
                idle_r = (st_max[0] > st_max[18]) ? st_max[0] : st_max[18];
                bound = ((2 * 32 + STARVE + LOCKMAX + 26 + 32) * cper) / hper + ((idle_r > 0) ? idle_r : 40) + 16 + ((ddr.lat_max > 21) ? ((ddr.lat_max - 21) * cper) / hper + 1 : 0);
                if (bound > TMO_H / 2) bound = TMO_H / 2;
                $display("TB_P10_AHB64: INFO contention[lat %0d..%0d]: %0d CPU transfers, loaded latency (hclk cycles): read min=%0d mean=%0d max=%0d, write min=%0d mean=%0d max=%0d, idle read max=%0d, bound=%0d, STARVE=%0d dclk=%0d hclk, hper=%0d cper=%0d",
                         ddr.lat_min, ddr.lat_max, xfer_total - n0, st_min[15], (st_n[15] > 0) ? st_sum[15] / st_n[15] : 0, mx_r, st_min[16], (st_n[16] > 0) ? st_sum[16] / st_n[16] : 0, mx_w,
                         idle_r, bound, STARVE, (STARVE * cper) / hper, hper, cper);
                chkd(C_A6_NOST, (xfer_total - n0) >= 40, xfer_total - n0, 40);
                chkd(C_A6_LAT, mx_r <= bound && mx_w <= bound, mx_r, bound);
            end
            $display("TB_P10_AHB64: INFO contention: VFB beats wr=%0d rd=%0d (n_drop_full=%0d n_underrun=%0d), DMA beats rd=%0d wr=%0d, worst CPU latency read=%0d write=%0d hclk cycles",
                     u_vfb.n_wr_beats, u_vfb.n_rd_beats, u_vfb.n_drop_full, u_vfb.n_underrun, dma_rd_beats, dma_wr_beats, a6_worst_r, a6_worst_w);
            vbad = u_vfb.n_rf_over + u_vfb.n_rd_unexp + u_vfb.n_rd_stale + u_vfb.n_drop_full;
            chkd(C_A6_VFB, vbad == 0, vbad, u_vfb.n_drop_full);
            chkd(C_A6_PROG, dma_rd_beats > 64 && dma_wr_beats > 64 && u_vfb.n_wr_beats > 16 && u_vfb.n_rd_beats > 64 && !dma_ch2_error && !dma_ch3_error && !dma_irq_error,
                 dma_rd_beats, u_vfb.n_rd_beats);
            audit(57600, 7936 - 24);
            // stop the other masters, then reset both sides of the DUT and the model to leave a clean state (queues of the other clients are not drained)
            dma_run = 1'b0; vid_run = 1'b0; hcy(400); vfb_rst_n = 1'b0;
            drst_set(1'b0); hrst_set(1'b0); ccy(8); drst_set(1'b1); hcy(4); hrst_set(1'b1); hcy(80);
            model_default;
            obs_filter_cpu = 1'b0; count_resync; shadow_resync;
            nw_c_cnt = 0; nw_d_cnt = 0; nw_p = 0;
        end
    endtask

    // ------------------------------------------------------------------ A7 CDC volume: many transfers at many phases, every read compared
    task automatic a7_batch(input integer n);
        integer i, dummy; reg [31:0] a; reg [2:0] sz; reg wr;
        begin
            sl_clear;
            for (i = 0; i < n && ns < NS - 40; i = i + 1) begin
                if (rr(100) < 35) sl_idle(1 + rr(3));
                sz = rr(2) ? 3'd3 : 3'd2; wr = (rr(100) < 42); a = pick_addr(sz);
                if (rr(100) < 25) sl_burst(a, wr, sz, rr(2) ? 3'd5 : 3'd3, 8, 0, jw(0), dummy);
                else sl_single(a, wr, sz, jw(0));
            end
            bus_run;
        end
    endtask
    task automatic grp_A7;
        integer start, target, aud, i, nbn, mn, unrel, nb, maxb;
        begin
            cur_grp = 6; obs_strict = 1'b1; obs_filter_cpu = 1'b0; allow_err = 1'b0; err_native_ok = 1'b0; wait_lim = 600; bfm_pol = 0;
            model_default; set_region(0, WINB); pool_init;
            start = xfer_total; target = start + cfg_nxfer; aud = start + 150000; nb = 0; maxb = cfg_nxfer / 20 + 200;
            while (xfer_total < target && !stop_req && nb < maxb) begin
                a7_batch(100); nb = nb + 1;
                if (nb % 40 == 0) begin model_rand; pool_init; end
                if (nb % 40 == 20) model_default;
                if (xfer_total > aud) begin quiesce(100); audit(0, WINB); aud = aud + 150000; end
            end
            model_default;
            chkd(C_A7_COUNT, xfer_total - start >= cfg_nxfer, xfer_total - start, cfg_nxfer);
            nbn = 0; for (i = 0; i < 16; i = i + 1) if (phb_cnt[i] > 0) nbn = nbn + 1;
            unrel = (cfg_dev > 0) || ((cfg_hper % cfg_cper) != 0 && (cfg_cper % cfg_hper) != 0);
            if (unrel) chkd(C_A7_PHASE, nbn >= 14, nbn, 16);
            quiesce(400); audit(0, WINB); count_check;
        end
    endtask

    // ------------------------------------------------------------------ A4 clock sweep inside one run: periods and phases changed at run time
    task automatic a2_quick;
        integer sz, ao, wr, i0; reg [31:0] a;
        begin
            allow_err = 1'b0; bfm_pol = rr(2);
            for (sz = 0; sz < 8; sz = sz + 1) for (ao = 0; ao < 8; ao = ao + 1) if (!legal_xfer(ao, sz[2:0])) begin
                sl_clear; a = beat_addr(rr(4096), 8 * rr(4)) | ao; wr = rr(2);
                sl_add(2'b10, 1'b1, a, wr[0], sz[2:0], 3'd0, jw(0));
                sl_single(beat_addr(70, 0), 1'b0, 3'd3, 64'd0);
                bus_run;
                chkd(C_A2_ERR, r_done[0] && r_err[0] && r_done[1] && !r_err[1], ao, sz);
            end
            bfm_pol = 0;
        end
    endtask
    task automatic grp_A4;
        integer ci, hp, cp, e0, kick, ntp; reg okd; reg [63:0] pdx2;
        begin
            cur_grp = 3; obs_strict = 1'b1; obs_filter_cpu = 1'b0; allow_err = 1'b0; err_native_ok = 1'b0; wait_lim = 600; bfm_pol = 0;
            model_default; set_region(0, 4096); pool_init;
            acc1(beat_addr(70, 0), 1'b1, 3'd3, 64'h7070_7070_7070_7070); probe_init;
            for (ci = 0; ci < 12; ci = ci + 1) begin
                case (ci)
                    0: begin hp = 20000; cp = 10000; kick = 0; end
                    1: begin hp = 20000; cp = 10000; kick = 2500; end
                    2: begin hp = 20000; cp = 10000; kick = 5000; end
                    3: begin hp = 20000; cp = 10000; kick = 7500; end
                    4: begin hp = 21700; cp = 9300;  kick = 0; end
                    5: begin hp = 20000; cp = 13700; kick = 0; end
                    6: begin hp = 18300; cp = 10000; kick = 0; end
                    7: begin hp = 7700;  cp = 10000; kick = 0; end
                    8: begin hp = 10000; cp = 10000; kick = 3000; end
                    9: begin hp = 15000; cp = 10000; kick = 0; end
                    10: begin hp = 20000; cp = 25000; kick = 0; end
                    default: begin hp = 20000; cp = 10100; kick = 0; end
                endcase
                hper = hp; cper = cp;
                if (kick != 0) begin cper = cp + kick; ccy(1); cper = cp; end
                hcy(6); ccy(6);
                e0 = n_errors;
                a1_lane(1); a1_raw(6); rand_batch(20, 50, 6, 20, 25); rand_batch(20, 60, 0, 0, 30);
                a2_quick;
                if (ci % 4 == 0) begin
                    a5_case(2, 3, 0, 9 + ci, 3, 0); a5_case(1, 2, 3, 1, 6, 1); a5_case(0, 1, 1, 2, 4, 0);
                end
                if (ci % 3 == 1) begin
                    wait_lim = TMO_H + 200; allow_err = 1'b1;
                    ddr.stall_all = 1'b1; acc1(beat_addr(70, 0), 1'b0, 3'd3, 64'd0);
                    chkd(C_A3_LAT, r_done[0] && r_err[0] && r_wait[0] >= TMO_H - 24 && r_wait[0] <= TMO_H + 96, r_wait[0], ci);
                    ddr.stall_all = 1'b0; probe_ok(ci, 300, ntp, okd, pdx2); allow_err = 1'b0; wait_lim = 600; ccy(200);
                end
                chk(C_A1_MODE, 1'b1);
            end
            hper = cfg_hper; cper = cfg_cper;
            quiesce(300); audit(0, 4096 + 256); audit(PB0, 256); count_resync;
        end
    endtask

    // ------------------------------------------------------------------ names, summary, main
    task automatic set_names;
        integer i;
        begin
            for (i = 0; i < NCHK; i = i + 1) begin chk_pass[i] = 0; chk_fail[i] = 0; cname[i] = "unused"; end
            cname[C_AHB_KNOWN] = "AHB.hready_hresp_known";   cname[C_AHB_IDLE] = "AHB.no_resp_without_xfer";
            cname[C_AHB_ERR1]  = "AHB.err_first_cycle_low";  cname[C_AHB_ERR2] = "AHB.err_second_cycle";
            cname[C_AHB_BOUND] = "AHB.wait_bound";           cname[C_AHB_RDKN] = "AHB.hrdata_known_on_read";
            cname[C_M_HOLD]    = "BFM.addr_ctl_stable";      cname[C_M_WDHOLD] = "BFM.hwdata_stable";
            cname[C_SB_ILL]    = "SB.illegal_gets_error";    cname[C_SB_UNEXP] = "SB.legal_no_error";
            cname[C_SB_RD]     = "SB.read_data";             cname[C_SB_RDOTH] = "SB.read_other_lane_zero";
            cname[C_SB_AUDIT]  = "SB.ddr_memory_vs_shadow";  cname[C_SB_UNC]   = "SB.uncertain_write_beat";
            cname[C_OBS_KN]    = "OBS.mi_ctl_known";         cname[C_OBS_CODE] = "OBS.cmd_code_000_001";
            cname[C_OBS_ALIGN] = "OBS.addr_beat_aligned";    cname[C_OBS_BURST] = "OBS.mi_burst_high";
            cname[C_OBS_END]   = "OBS.wr_end_eq_en";         cname[C_OBS_CSTAB] = "OBS.cmd_stable_till_ready";
            cname[C_OBS_WSTAB] = "OBS.wdata_stable_till_rdy"; cname[C_OBS_CMD]  = "OBS.cmd_matches_ahb";
            cname[C_OBS_MASK]  = "OBS.wmask_exact_bytes";    cname[C_OBS_WDATA] = "OBS.wdata_lane_data";
            cname[C_OBS_UNXC]  = "OBS.no_unexpected_cmd";    cname[C_OBS_UNXD] = "OBS.no_unexpected_wdata";
            cname[C_OBS_DRAIN] = "OBS.accepted_reached_ddr"; cname[C_OBS_CNT]  = "OBS.model_counters";
            cname[C_DUT_ERR]   = "DUT.err_flags_zero";       cname[C_DUT_KN]   = "DUT.status_known";
            cname[C_A1_LHI]    = "A1.lane_word_hi";          cname[C_A1_LLO]   = "A1.lane_word_lo";
            cname[C_A1_LDW]    = "A1.lane_dword";            cname[C_A1_BE]    = "A1.byte_enable_only";
            cname[C_A1_RAW]    = "A1.raw_coherence";         cname[C_A1_FOR]   = "A1.foreign_ignored";
            cname[C_A1_MAP]    = "A1.addr_map";              cname[C_A1_ALIAS] = "A1.bit31_alias";
            cname[C_A1_BURST]  = "A1.burst_data";            cname[C_A1_MODE]  = "A1.batch_clean";
            cname[C_A2_NODDR]  = "A2.err_no_ddr_access";     cname[C_A2_NEXT]  = "A2.next_xfer_after_err";
            cname[C_A2_ERR]    = "A2.err_two_cycle";         cname[C_A2_BURST] = "A2.err_burst";
            cname[C_A3_TMO]    = "A3.timeout_error";         cname[C_A3_LAT]   = "A3.timeout_latency";
            cname[C_A3_NOPRE]  = "A3.no_premature_timeout";  cname[C_A3_FAST]  = "A3.failfast_quick_error";
            cname[C_A3_REC]    = "A3.recovery_after_release"; cname[C_A3_STALE] = "A3.no_stale_data";
            cname[C_A3_DROP]  = "A3.lockout_until_reset";
            cname[C_A3_NOREPL] = "A3.failfast_no_ddr_access";
            cname[C_A5_REC]    = "A5.recover_after_reset";   cname[C_A5_STALE] = "A5.no_stale_response";
            cname[C_A5_ERRDDR] = "A5.err_while_ddr_reset";
            cname[C_A5_USE]    = "A5.usable_after_reset";    cname[C_A5_QUIET] = "A5.no_late_replay";
            cname[C_A6_NOST]   = "A6.no_starvation";         cname[C_A6_LAT]   = "A6.latency_bound";
            cname[C_A6_VFB]    = "A6.vfb_side_clean";        cname[C_A6_PROG]  = "A6.traffic_progress";
            cname[C_A7_COUNT]  = "A7.transfer_count";        cname[C_A7_PHASE] = "A7.phase_coverage";
            cname[C_TB_DONE]   = "TB.scenario_completed";    cname[C_TB_HANG]  = "TB.bfm_hang_abort";
            for (i = 0; i < 16; i = i + 1) begin g_chk[i] = 0; g_err[i] = 0; gname[i] = "-"; end
            gname[0] = "A1 basic"; gname[1] = "A2 errors"; gname[2] = "A3 timeout"; gname[3] = "A4 clocks"; gname[4] = "A5 resets";
            gname[5] = "A6 contention"; gname[6] = "A7 volume";
        end
    endtask

    reg trace_on;
    initial trace_on = 1'b0;
    always @(posedge hclk) if (trace_on) $display("TR h %0t rst=%b sel=%b trn=%b a=%h wr=%b sz=%0d wd=%h | rdy=%b rsp=%b rd=%h | dp=%b ud_rdy=%b", $time, hresetn_m, m_hsel, m_htrans, m_haddr, m_hwrite, m_hsize, m_hwdata[31:0], m_hready, m_hresp, m_hrdata[31:0], mon_dp_v, hresetn_d);
    always @(posedge clk) if (trace_on) $display("TR c %0t rst=%b/%b cmd_en=%b cmd=%b addr=%h cr=%b | wd_en=%b wdr=%b mask=%h wd=%h | rdv=%b busy=%b err=%b", $time, rst_n_m, rst_n_d, x_cmd_en, x_cmd, x_addr, n_cmd_ready, x_wr_data_en, n_wr_data_rdy, x_wr_data_mask, x_wr_data[31:0], n_rd_data_valid, client_busy, dut_err);
    integer c5k, c5d, c5e, c5y, c5w, c5s;
    reg done_printed;
    initial done_printed = 1'b0;
    task automatic print_summary;
        integer i, mn, nbn; integer c, mean10;
        begin
            if (!done_printed) begin
                done_printed = 1'b1;
                $display("TB_P10_AHB64: INFO config hper=%0d cper=%0d hph=%0d cph=%0d seed=%0d scale=%0d inj=%0d grp=%0h drift=%0d/%0d/%0d", cfg_hper, cfg_cper, cfg_hph, cfg_cph, cfg_seed, cfg_scale, cfg_inj, cfg_grp, cfg_dh, cfg_dc, cfg_dev);
                for (i = 0; i < 16; i = i + 1) if (g_chk[i] > 0) $display("TB_P10_AHB64: GROUP %0s checks=%0d errors=%0d", gname[i], g_chk[i], g_err[i]);
                for (i = 0; i < NCHK; i = i + 1) if (chk_pass[i] + chk_fail[i] > 0) $display("TB_P10_AHB64: CHECK %0s pass=%0d fail=%0d", cname[i], chk_pass[i], chk_fail[i]);
                for (c = 0; c < 24; c = c + 1) if (st_n[c] > 0) begin
                    mean10 = (st_sum[c] * 10) / st_n[c];
                    $display("TB_P10_AHB64: INFO latency_hclk group=%0s type=%0s n=%0d min=%0d mean=%0d.%0d max=%0d", gname[c / 3], (c % 3 == 0) ? "read" : ((c % 3 == 1) ? "write" : "illegal_error"),
                             st_n[c], st_min[c], mean10 / 10, mean10 % 10, st_max[c]);
                end
                if (tm_n > 0) $display("TB_P10_AHB64: INFO timeout_error_start_hclk n=%0d min=%0d max=%0d (TIMEOUT=%0d)", tm_n, tm_min, tm_max, TMO_H);
                if (ff_n > 0) $display("TB_P10_AHB64: INFO legal_xfer_fast_error_hclk n=%0d min=%0d max=%0d", ff_n, ff_min, ff_max);
                nbn = 0; mn = 1 << 30; for (i = 0; i < 16; i = i + 1) begin if (phb_cnt[i] > 0) nbn = nbn + 1; if (phb_cnt[i] < mn) mn = phb_cnt[i]; end
                $display("TB_P10_AHB64: INFO phase_bins_hit=%0d/16 min_bin=%0d xfers=%0d illegal=%0d error_resp_legal=%0d late_write_performed=%0d not_performed=%0d next_transfer_cancels=%0d", nbn, mn, xfer_total, n_ill, n_err_resp, late_perf, late_not, bfm_cancels);
                $display("TB_P10_AHB64: INFO hrdata_unknown_cycles=%0d (hrdata is only checked in read-data cycles; HRDATA is don't care otherwise)", hx_cnt);
                nbn = 0; for (i = 0; i < 16; i = i + 1) if (phf[i] > 0) nbn = nbn + 1;
                if (nbn > 0) begin
                    $write("TB_P10_AHB64: INFO read_mismatch_by_phase_bin:");
                    for (i = 0; i < 16; i = i + 1) $write(" %0d", phf[i]);
                    $write("\n");
                end
                if (n_errors == 0) $display("TB_P10_AHB64: PASS checks=%0d errors=0", n_checks);
                else $display("TB_P10_AHB64: FAIL checks=%0d errors=%0d first=%0s", n_checks, n_errors, (first_fail >= 0) ? cname[first_fail] : "none");
            end
        end
    endtask
    always @(posedge stop_req) begin
        #(2 * SKEW); print_summary; $fatal(1, "TB_P10_AHB64: stopped at the first failure");
    end

    // global watchdog (simulated time)
    initial begin
        wait (cfg_done);
        #(cfg_maxms * 64'd1000000000);
        $display("TB_P10_AHB64: MISMATCH watchdog expired after %0d ms", cfg_maxms);
        n_errors = n_errors + 1; chk_fail[C_TB_DONE] = chk_fail[C_TB_DONE] + 1; if (first_fail < 0) first_fail = C_TB_DONE;
        print_summary; $fatal(1, "TB_P10_AHB64: watchdog");
    end

    initial begin : main
        integer ok;
        n_checks = 0; n_errors = 0; first_fail = -1; cur_grp = 0; maxprint = 6; cfg_done = 1'b0;
        set_names;
        cfg_hper = 20000; cfg_cper = 10000; cfg_hph = 0; cfg_cph = 0; cfg_seed = 1; cfg_scale = 100; cfg_inj = 0; cfg_grp = 32'h7F; cfg_nxfer = 20000;
        cfg_maxms = 2000; cfg_dh = 0; cfg_dc = 0; cfg_dev = 0; cfg_latmin = 0; cfg_latmax = 0; cfg_pcmd = 0; cfg_pdata = 0; cfg_verbose = 0; cfg_stopfail = 0;
        ok = $value$plusargs("HPER=%d", cfg_hper); ok = $value$plusargs("CPER=%d", cfg_cper); ok = $value$plusargs("HPH=%d", cfg_hph); ok = $value$plusargs("CPH=%d", cfg_cph);
        ok = $value$plusargs("SEED=%d", cfg_seed); ok = $value$plusargs("SCALE=%d", cfg_scale); ok = $value$plusargs("INJ=%d", cfg_inj); ok = $value$plusargs("GRP=%h", cfg_grp);
        ok = $value$plusargs("NXFER=%d", cfg_nxfer); ok = $value$plusargs("MAXMS=%d", cfg_maxms); ok = $value$plusargs("DRIFT_H=%d", cfg_dh); ok = $value$plusargs("DRIFT_C=%d", cfg_dc);
        ok = $value$plusargs("DRIFT_EVERY=%d", cfg_dev); ok = $value$plusargs("LATMIN=%d", cfg_latmin); ok = $value$plusargs("LATMAX=%d", cfg_latmax);
        ok = $value$plusargs("A6US=%d", a6_us); ok = $value$plusargs("PCMD=%d", cfg_pcmd); ok = $value$plusargs("PDATA=%d", cfg_pdata);
        if ($test$plusargs("STOPFAIL")) cfg_stopfail = 1;
        if ($test$plusargs("VERBOSE")) cfg_verbose = 1;
        if (cfg_dev > 0 && cfg_dh == 0 && cfg_dc == 0) cfg_dh = 10;
        rs = 32'h2545F491 ^ (cfg_seed * 32'h9E3779B1);
        if (rs == 32'd0) rs = 32'h1;
        cfg_done = 1'b1;
        model_default;
        // power-on reset: both domains, released synchronously
        #1;
        repeat (12) @(posedge clk); hrst_set(1'b0); repeat (3) @(posedge hclk);
        drst_set(1'b1); repeat (4) @(posedge clk); hrst_set(1'b1);
        repeat (40) @(posedge hclk);
        inj_active = 1'b1;
        if ($test$plusargs("A5ONE")) begin
            ok = $value$plusargs("A5K=%d", c5k); ok = $value$plusargs("A5D=%d", c5d); ok = $value$plusargs("A5E=%d", c5e);
            ok = $value$plusargs("A5Y=%d", c5y); ok = $value$plusargs("A5W=%d", c5w); ok = $value$plusargs("A5S=%d", c5s);
            cur_grp = 4; set_region(0, 8192); pool_init; wait_lim = TMO_H + 200; probe_init;
            if ($test$plusargs("TRACE")) trace_on = 1'b1;
            if ($test$plusargs("A5STREAM")) a5_stream; else if ($test$plusargs("A5DDRERR")) a5_ddr_reset_err; else
            a5_case(c5k, c5d, c5e, c5y, c5w, c5s);
            trace_on = 1'b0; quiesce(100); print_summary; if (n_errors != 0) $fatal(1, "failed"); else $finish;
        end
        if (cfg_grp[0]) begin if (cfg_verbose) $display("TB_P10_AHB64: INFO start A1 t=%0t", $time); grp_A1; chk(C_TB_DONE, 1'b1); end
        if (cfg_grp[1]) begin if (cfg_verbose) $display("TB_P10_AHB64: INFO start A2 t=%0t", $time); grp_A2; chk(C_TB_DONE, 1'b1); end
        if (cfg_grp[2]) begin if (cfg_verbose) $display("TB_P10_AHB64: INFO start A3 t=%0t", $time); grp_A3; chk(C_TB_DONE, 1'b1); end
        if (cfg_grp[3]) begin if (cfg_verbose) $display("TB_P10_AHB64: INFO start A4 t=%0t", $time); grp_A4; chk(C_TB_DONE, 1'b1); end
        if (cfg_grp[4]) begin if (cfg_verbose) $display("TB_P10_AHB64: INFO start A5 t=%0t", $time); grp_A5; chk(C_TB_DONE, 1'b1); end
        if (cfg_grp[5]) begin if (cfg_verbose) $display("TB_P10_AHB64: INFO start A6 t=%0t", $time); grp_A6; chk(C_TB_DONE, 1'b1); end
        if (cfg_grp[6]) begin if (cfg_verbose) $display("TB_P10_AHB64: INFO start A7 t=%0t", $time); grp_A7; chk(C_TB_DONE, 1'b1); end
        // end
        cur_grp = 0; quiesce(200);
        print_summary;
        if (n_errors != 0) $fatal(1, "TB_P10_AHB64 failed"); else $finish;
    end
endmodule
