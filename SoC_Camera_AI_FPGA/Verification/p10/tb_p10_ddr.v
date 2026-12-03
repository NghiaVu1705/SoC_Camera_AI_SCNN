// tb_p10_ddr.v - independent native-UI testbench for eits_p10_ddr_subsys (Verification Plan VM-02b, with the load sweep,
// multi-master and camera-FIFO latency items; VM-02c / VI-14 are other lanes).  Written from Spec v2.4 (CR-P0-12, Appendix D.6,
// 7.4 T-01/T-02/T-05, 9.1.1), the RTL / Verification plans, INTERFACE.md 4.5-4.8 and the executable standard (ddr3_native_model.v,
// vfb_behav_model.v, eits_vid_ddr_mon.v, tb_soc_top_v2.v); only the module headers of the DUT files were read.
//
// Verdict line (last line of the log):  TB_P10_DDRNAT: PASS checks=N errors=0   |   TB_P10_DDRNAT: FAIL checks=N errors=M
// plusargs: +GM=<hex group mask: bit1 G1 .. bit9 G9, bit10 = arbiter-level bench B (counted in G1)>  +SEED=<n>  +SCALE=<n>  +SOAK=<UI cycles>
//           +INJ=<n> (+INJA/+INJB) black-box fault injection (see run_p10_ddr.sh inj)  +G1SEL/+G2SEL sub-selection  +DMACC=1 (see F1)  +VERBOSE=<n>
//
// Structure
//   p10n_env       fault-injection shim (DUT <-> model) + address-window translator + the UNMODIFIED ddr3_native_model +
//                  passive observer: protocol rules at mi_*, attribution of every native command to a master request, byte accurate
//                  sparse shadow memory kept in COMMAND order (a read after a write command to the same beat must return it), pairing of
//                  command k with write data k, read return check, deferred client delivery scoreboard, closure of every queue
//   p10n_benchA    eits_p10_ddr_subsys + env + masters: synthetic native-UI VFB port, vfb_behav_model with video timing (reduced geometry,
//                  real 1280 pixel / 1650 clock lines and real display : camera rate ratio), DMA descriptor / stream masters (clients 2, 3),
//                  AHB-Lite CPU master (client 4), V2 monitors on both sides, latency / throughput collectors
//   p10n_benchB    eits_p10_ddr_arb alone with five behavioural clients (INTERFACE.md 4.5): byte-enable conversion of every write client,
//                  requests of 1..255 beats, tags, rdata_last, one completion per request, credits / busy / err
//   tb_p10_ddr     clocks, check accounting, group sequencer
// The model holds only 6 MiB: the eight engine / CPU / ring areas (128 KiB windows) are folded into free beats 0x2000..0x9FFF of that window by an
// injective translator between DUT and model (the observer works in DUT space: any aliasing / wrong native address is caught there).
//
// Requirement -> check map (check names are printed with every MISMATCH and in the final per-check table)
//   CR-P0-12 (1) cmd 000 write / 001 read ..... MI_CMD_CODE, MI_WR_ATTR, MI_RD_ATTR, VFB_BADCMD (invalid VFB codes swallowed, err[4])
//   CR-P0-12 (2) addr = byte >> 2, beat aligned  MI_ADDR_ALIGN, MI_ADDR_RANGE, MI_WR_ATTR / MI_RD_ATTR (address equals the master's byte[30:5]), M_OOB
//   CR-P0-12 (3) mask 1 = masked ............... MI_WR_MASK (exact mask of every write: VFB native masks, CPU lanes, byte enables of bench B), MI_WR_DATA
//   CR-P0-12 (4) one beat per command, data may precede / coincide with / follow the command, wr_data_end = en
//                MI_CLOSE (no lost / duplicated beat), MI_END_EQ, MI_BURST, MI_CMD_HOLD / MI_DAT_HOLD, MI_SKEW_OVF, all four model skew modes in G1
//   read path .................................... MI_RD_RET, MI_RD_NOCMD, CL_RD_DATA, CL_RD_EARLY, CL_RD_END, D_LAST, A_DATA, A_LANE
//   G2 VFB loop .................................. V_FRAME, V_PIXELS, V_SEQ, V_DROP, V_UNDER, V_UNEXP, VM_FLAGS, V_STALL_RECOV, V_RST_RECOV
//   G3 / G5 load, camera FIFO .................... L_VFB_BOUND, L_CPU_BOUND, L_PROGRESS, L_FIFO_MARGIN (+ MEAS lines: latency min/mean/p99/max, beats per cycle)
//   G4 DMA ....................................... D_DONE, D_ERROR, D_IRQ, D_ORDER, D_TIMEOUT, D_STATUS, D_CONCUR, T_DMA_RD / T_DMA_WR
//   G6 CPU window ................................ A_RESP, A_DATA, A_LANE, A_ERR_PROTO, A_TIMEOUT, T_AHB
//   G7 address map ............................... MI_WR_ATTR / MI_RD_ATTR (no aliasing between areas), M_OOB, MI_MODEL_CNT
//   G8 reset ..................................... R_STALE, R_QUEUES, R_ERR, MI_IDLE_RESET, MI_CLOSE
//   status ....................................... CL_CREDIT, CL_BUSY, CL_ERR, CL_X, D_STATUS;  bench B: B_TAG, B_LAST, B_DONE
//   timeouts ..................................... T_VFB, T_QUIET, T_GLOBAL
// Groups: G1 conformance, G2 VFB loop, G3 load sweep, G4 multi-master DMA, G5 camera ring + VFB + engine, G6 CPU window, G7 address map,
// G8 reset, G9 randomised soak; G10 (sensitivity) is the +INJ campaign driven by run_p10_ddr.sh inj.
// F1 (RTL finding, G4 sweep g4_chain_collide): a chained next-descriptor fetch of one DMA channel that coincides with the start of the
// other channel is lost and the channel never completes (no error, no timeout).  Outside that sweep the load / soak groups use single
// descriptor chains whenever both channels are active (+DMACC=1 lifts this to re-test after an RTL fix).
`timescale 1ns/1ps
`define C_EXPQ_OVF 1
`define C_CL_RD_DATA 2
`define C_CL_RD_EARLY 3
`define C_MI_RD_RET 4
`define C_MI_WR_MASK 5
`define C_MI_WR_DATA 6
`define C_MI_WR_ATTR 7
`define C_TB_ALIAS 8
`define C_MI_RD_ATTR 9
`define C_MI_RD_NOCMD 10
`define C_MI_CTRL_X 11
`define C_MI_CMD_CODE 12
`define C_MI_ADDR_ALIGN 13
`define C_MI_ADDR_RANGE 14
`define C_MI_BURST 15
`define C_MI_END_EQ 16
`define C_MI_CMD_HOLD 17
`define C_MI_DAT_HOLD 18
`define C_MI_IDLE_RESET 19
`define C_MI_CLOSE 20
`define C_MI_MODEL_CNT 21
`define C_MI_SKEW_OVF 22
`define C_M_OOB 23
`define C_CL_RD_END 24
`define C_D_ORDER 25
`define C_D_LAST 26
`define C_T_DMA_RD 27
`define C_D_ERROR 28
`define C_D_DONE 29
`define C_D_IRQ 30
`define C_T_DMA_WR 31
`define C_A_RESP 32
`define C_A_DATA 33
`define C_A_LANE 34
`define C_T_AHB 35
`define C_A_ERR_PROTO 36
`define C_T_QUIET 37
`define C_CL_X 38
`define C_CL_CREDIT 39
`define C_CL_ERR 40
`define C_D_STATUS 41
`define C_VFB_BADCMD 42
`define C_V_PIXELS 43
`define C_V_FRAME 44
`define C_V_SEQ 45
`define C_V_UNEXP 46
`define C_V_DROP 47
`define C_V_UNDER 48
`define C_VM_FLAGS 49
`define C_T_VFB 50
`define C_V_STALL_RECOV 51
`define C_V_RST_RECOV 52
`define C_D_TIMEOUT 53
`define C_D_CONCUR 54
`define C_R_STALE 55
`define C_R_QUEUES 56
`define C_R_ERR 57
`define C_L_PROGRESS 58
`define C_L_VFB_BOUND 59
`define C_L_CPU_BOUND 60
`define C_L_FIFO_MARGIN 61
`define C_A_TIMEOUT 62
`define C_CL_BUSY 63
`define C_B_DONE 64
`define C_B_TAG 65
`define C_B_LAST 66
`define C_T_GLOBAL 67

// ============================================================================================================================
// p10n_env : injection shim + address window translator + UNMODIFIED native model + passive observer / scoreboard
//
// DUT side (d_*) is the native UI as seen from the DUT (the DUT is the master).  Everything else sees the signals AFTER the
// shim (s_* / m_*), exactly like a DUT that really misbehaves would be seen; the observer therefore catches a corrupted
// stream the same way it would catch a buggy DUT.  The only things the shim sees on the DUT inputs are the model's answers.
//
// Address spaces: "DUT space" = what the DUT drives on mi_addr (word address); "model space" = what the model sees.  The model
// holds only 6 MiB (beat < 0x30000).  With xl_en=1 the eight engine/CPU/ring areas (128 KiB windows) are folded into free beats
// 0x2000..0x9FFF of the model window (injective), every other address passes through (so VFB frames stay where the V2 harness
// puts them and bit-30 addresses stay out of range as documented).  The observer works in DUT space.
// ============================================================================================================================
module p10n_env #(
    parameter [31:0]  SEED       = 32'h1BAD_B002,
    parameter integer P_CMD      = 200,
    parameter integer P_DATA     = 200,
    parameter integer LAT_MIN    = 9,
    parameter integer LAT_MAX    = 21,
    parameter integer REF_PERIOD = 780,
    parameter integer REF_LEN    = 26
) (
    input  wire         clk,
    input  wire         arst_n,          // model reset (calibration), asynchronous
    input  wire         dut_rst_n,       // DUT reset as seen by the observer
    input  wire         obs_en,          // protocol checks armed (low around reset)
    input  wire [2:0]   d_cmd,
    input  wire         d_cmd_en,
    input  wire [28:0]  d_addr,
    output wire         d_cmd_ready,
    output wire         d_wr_data_rdy,
    input  wire [255:0] d_wr_data,
    input  wire         d_wr_data_en,
    input  wire         d_wr_data_end,
    input  wire [31:0]  d_wr_data_mask,
    output wire [255:0] d_rd_data,
    output wire         d_rd_data_valid,
    output wire         d_rd_data_end,
    input  wire [4:0]   grant_sideband,
    input  wire         d_burst
);
    localparam integer QD  = 4096;                 // per-client expectation queue depth
    localparam integer WCD = 64;                   // command / data pairing FIFOs
    localparam integer RQD = 256;                  // outstanding read queue
    localparam integer SHB = 17;
    localparam integer SHN = 1 << SHB;             // shadow hash table
    localparam [25:0]  OOB_BEAT = 26'h30000;       // 0x180000 words / 8 words per beat: the model's hard-coded window

    // injection ids (run_p10_ddr.sh knows the same numbers)
    localparam [7:0] I_NONE = 8'd0, I_MASK_INV = 8'd1, I_MASK_ZERO = 8'd2, I_CMD_SWAP = 8'd3, I_ADDR_B3 = 8'd4, I_ADDR_B10 = 8'd5,
                     I_RD_DROP = 8'd6, I_RD_DUP = 8'd7, I_RD_SWAP = 8'd8, I_RD_EARLY = 8'd9, I_RDY_LOW = 8'd10, I_WDAT_BIT = 8'd11,
                     I_WCMD_DROP = 8'd12, I_WCMD_DUP = 8'd13, I_WEND0 = 8'd14, I_BURST0 = 8'd15, I_EXTRA_RD = 8'd16,
                     I_RD_BIT = 8'd18, I_HOLD_BREAK = 8'd19, I_MEM_FLIP = 8'd20, I_WDAT_SWAP = 8'd21;

    // ------------------------------------------------------------------ control (written by the bench through hierarchical names)
    reg [7:0] inj     = 8'd0;                      // fault injection selector
    integer   inj_a   = 0;                         // event index / cycle parameter of the injection
    integer   inj_b   = 0;                         // second parameter (start cycle for time based injections)
    reg       xl_en   = 1'b1;                      // address window translation
    reg       allow_hi = 1'b0;                     // allow beats with byte bit 30 (G7 out-of-range test)
    integer   cyc     = 0;
    reg       p_cpend = 1'b0, p_dpend = 1'b0;     // previous cycle: command / data presented but not accepted
    always @(posedge clk) cyc <= cyc + 1;

    // ------------------------------------------------------------------ the model
    wire         r_cmd_ready, r_wr_data_rdy, r_rd_data_valid, r_rd_data_end;
    wire [255:0] r_rd_data;
    reg  [2:0]   s_cmd;   reg s_cmd_en;  reg [28:0] s_addr;
    reg  [255:0] s_wdata; reg s_wen;     reg s_wend;  reg [31:0] s_wmask; reg s_burst;
    wire         m_cmd_en, m_wen;
    wire [28:0]  m_addr;
    reg          blk;                              // IP "not ready": commands do not reach the model
    reg          dropc;                            // swallow the write command presented now
    reg          xcmd;                             // spurious command inserted by the shim
    reg          xwr;                              // ... a write command (else a read)
    reg [28:0]   xaddr;

    function [25:0] xl_beat(input [25:0] b);
        reg [13:0] hi;
        begin
            hi = b[25:12];
            xl_beat = b;
            if (xl_en) begin
                case (hi)
                    14'h0800: xl_beat = 26'h002000 + {14'd0, b[11:0]};     // heap        0x1000_0000
                    14'h0810: xl_beat = 26'h003000 + {14'd0, b[11:0]};     // weights     0x1020_0000
                    14'h0814: xl_beat = 26'h004000 + {14'd0, b[11:0]};     // records     0x1028_0000
                    14'h0818: xl_beat = 26'h005000 + {14'd0, b[11:0]};     // output ring 0x1030_0000
                    14'h0820: xl_beat = 26'h006000 + {14'd0, b[11:0]};     // LIF shadow  0x1040_0000
                    14'h0822: xl_beat = 26'h007000 + {14'd0, b[11:0]};     // CPU wkspace 0x1044_0000
                    14'h1000: xl_beat = 26'h008000 + {14'd0, b[11:0]};     // camera ring 0x2000_0000
                    14'h1800: xl_beat = 26'h009000 + {14'd0, b[11:0]};     // event spool 0x3000_0000
                    default: ;
                endcase
            end
        end
    endfunction
    function is_oob(input [25:0] b);
        reg [25:0] mb;
        begin mb = xl_beat(b); is_oob = (mb >= OOB_BEAT); end
    endfunction

    assign m_cmd_en = (s_cmd_en & ~blk & ~dropc) | xcmd;
    assign m_wen    = s_wen & ~blk;
    wire   m_wend   = s_wend & ~blk;
    wire [2:0]   m_cmd   = xcmd ? (xwr ? 3'b000 : 3'b001) : s_cmd;
    wire [28:0]  m_a_dut = xcmd ? xaddr : s_addr;                                      // DUT space (after shim)
    assign m_addr   = {xl_beat(m_a_dut[28:3]), m_a_dut[2:0]};

    ddr3_native_model #(.SEED(SEED), .P_CMD(P_CMD), .P_DATA(P_DATA), .LAT_MIN(LAT_MIN), .LAT_MAX(LAT_MAX),
                        .REF_PERIOD(REF_PERIOD), .REF_LEN(REF_LEN)) u_model (
        .clk(clk), .rst_n(arst_n),
        .cmd(m_cmd), .cmd_en(m_cmd_en), .addr(m_addr), .cmd_ready(r_cmd_ready),
        .wr_data_rdy(r_wr_data_rdy), .wr_data(s_wdata), .wr_data_en(m_wen), .wr_data_end(m_wend), .wr_data_mask(s_wmask),
        .rd_data(r_rd_data), .rd_data_valid(r_rd_data_valid), .rd_data_end(r_rd_data_end));

    // ------------------------------------------------------------------ shim DUT -> model
    integer n_wc_seen = 0, n_wd_seen = 0, n_rr_seen = 0;           // events as seen by the DUT view (for "Nth event" injections)
    reg     once = 1'b0;                                           // one-shot memory of the injection
    reg [255:0] wd_prev = 256'd0;
    reg [28:0]  last_wa = 29'd0;
    always @* begin
        s_cmd = d_cmd; s_cmd_en = d_cmd_en; s_addr = d_addr; s_wdata = d_wr_data; s_wen = d_wr_data_en;
        s_wend = d_wr_data_end; s_wmask = d_wr_data_mask; s_burst = d_burst;
        blk = 1'b0; dropc = 1'b0; xcmd = 1'b0; xwr = 1'b0; xaddr = 29'd0;
        case (inj)
            I_MASK_INV:  s_wmask = ~d_wr_data_mask;
            I_MASK_ZERO: s_wmask = 32'd0;
            I_CMD_SWAP:  s_cmd = {d_cmd[2:1], ~d_cmd[0]};
            I_ADDR_B3:   s_addr = {d_addr[28:4], ~d_addr[3], d_addr[2:0]};
            I_ADDR_B10:  s_addr = {d_addr[28:11], ~d_addr[10], d_addr[9:0]};
            I_WEND0:     s_wend = 1'b0;
            I_BURST0:    s_burst = 1'b0;
            I_RDY_LOW:   blk = (cyc >= inj_b);
            I_WDAT_BIT:  if (d_wr_data_en && n_wd_seen == inj_a) s_wdata[17] = ~d_wr_data[17];
            I_WDAT_SWAP: if (d_wr_data_en && n_wd_seen == inj_a + 1) s_wdata = wd_prev;      // beat N+1 carries the data of beat N
            I_WCMD_DROP: dropc = d_cmd_en && (d_cmd == 3'b000) && r_cmd_ready && (n_wc_seen == inj_a) && !once;
            I_HOLD_BREAK: if (d_cmd_en && !r_cmd_ready && p_cpend && (cyc >= inj_b) && !once) s_cmd_en = 1'b0;   // drop an unaccepted command for one cycle
            I_WCMD_DUP:  begin xcmd = (once == 1'b0) && (n_wc_seen >= inj_a + 1) && !d_cmd_en && r_cmd_ready; xwr = 1'b1; xaddr = last_wa; end
            I_EXTRA_RD:  begin xcmd = (once == 1'b0) && (cyc >= inj_b) && !d_cmd_en && r_cmd_ready; xaddr = 29'h0000_0100; end
            default: ;
        endcase
    end
    wire acc_cmd = m_cmd_en & r_cmd_ready;
    wire acc_dat = m_wen & r_wr_data_rdy;
    wire dv_wc   = (d_cmd_en === 1'b1) && r_cmd_ready && !blk && (d_cmd == 3'b000);      // DUT view: a write command was accepted
    wire dv_wd   = (d_wr_data_en === 1'b1) && r_wr_data_rdy && !blk;                    // DUT view: a write data beat was accepted
    always @(posedge clk) begin
        if (dut_rst_n) begin
            if (dv_wc) begin n_wc_seen <= n_wc_seen + 1; last_wa <= d_addr; if (dropc) once <= 1'b1; end
            if (xcmd && r_cmd_ready) once <= 1'b1;
            if (inj == I_HOLD_BREAK && d_cmd_en && !r_cmd_ready && p_cpend && cyc >= inj_b) once <= 1'b1;
            if (dv_wd) begin n_wd_seen <= n_wd_seen + 1; wd_prev <= d_wr_data; end
        end
        if (inj == I_MEM_FLIP && cyc == inj_b) begin : scrub integer fb; for (fb = 0; fb < 64; fb = fb + 1) u_model.flip_mem(inj_a + fb, 21); end   // static memory corruption of 64 beats
        if (inj == 8'd22 && cyc == inj_b) u_model.drop_reads = 1'b1;          // model hook: the IP stops returning read data
        if (inj == 8'd23 && cyc == inj_b) u_model.inj_rd = 1'b1;              // model hook: one read return without a command
    end

    // ------------------------------------------------------------------ shim model -> DUT (read return path)
    reg [255:0] of_d [0:15];
    integer     of_wp = 0, of_rp = 0;
    reg         sw_v = 1'b0;
    reg [255:0] sw_d = 256'd0;
    reg [255:0] last_rd = 256'd0;
    reg         dup_pend = 1'b0;
    reg         o_v = 1'b0;
    reg [255:0] o_d = 256'd0;
    reg         early_done = 1'b0;
    wire        rpath = (inj == I_RD_DUP) || (inj == I_RD_SWAP);
    always @(posedge clk) begin
        if (r_rd_data_valid) begin
            n_rr_seen <= n_rr_seen + 1;
            last_rd   <= r_rd_data;
        end
        if (rpath) begin
            // push side
            if (r_rd_data_valid) begin
                if (inj == I_RD_SWAP && n_rr_seen == inj_a) begin sw_v <= 1'b1; sw_d <= r_rd_data; end
                else begin
                    of_d[of_wp % 16] = r_rd_data; of_wp = of_wp + 1;
                    if (inj == I_RD_SWAP && n_rr_seen == inj_a + 1 && sw_v) begin of_d[of_wp % 16] = sw_d; of_wp = of_wp + 1; sw_v <= 1'b0; end
                    if (inj == I_RD_DUP && n_rr_seen == inj_a) begin of_d[of_wp % 16] = r_rd_data; of_wp = of_wp + 1; end
                end
            end
            // pop side: one beat per cycle through the output register
            if (of_wp != of_rp) begin o_v <= 1'b1; o_d <= of_d[of_rp % 16]; of_rp = of_rp + 1; end
            else begin o_v <= 1'b0; end
        end else begin
            o_v <= 1'b0;
        end
        if (inj == I_RD_EARLY && cyc >= inj_b && !early_done && !r_rd_data_valid) early_done <= 1'b1;
    end
    wire        bit_hit = (inj == I_RD_BIT) && r_rd_data_valid && (n_rr_seen == inj_a);
    wire        drop_hit = (inj == I_RD_DROP) && r_rd_data_valid && (n_rr_seen == inj_a);
    wire        early_now = (inj == I_RD_EARLY) && (cyc >= inj_b) && !early_done && !r_rd_data_valid;
    assign d_rd_data_valid = rpath ? o_v : ((r_rd_data_valid & ~drop_hit) | early_now);
    assign d_rd_data       = rpath ? o_d : (early_now ? {8{32'hC0DE_0BAD}} : (bit_hit ? (r_rd_data ^ (256'd1 << 77)) : r_rd_data));
    assign d_rd_data_end   = d_rd_data_valid;
    assign d_cmd_ready     = r_cmd_ready & ~blk;
    assign d_wr_data_rdy   = r_wr_data_rdy & ~blk;

    // ------------------------------------------------------------------ expectation queues (producers = masters, consumer = observer)
    reg [25:0]  qw_a [0:5*QD-1];
    reg [255:0] qw_d [0:5*QD-1];
    reg [31:0]  qw_m [0:5*QD-1];
    integer     qw_wp [0:4];
    integer     qw_rp [0:4];
    reg [25:0]  qr_a [0:5*QD-1];
    integer     qr_wp [0:4];
    integer     qr_rp [0:4];
    reg [255:0] qd_d [0:5*QD-1];
    reg [31:0]  qd_u [0:5*QD-1];
    integer     qd_wp [0:4];
    integer     qd_rp [0:4];
    integer     qi;
    initial for (qi = 0; qi < 5; qi = qi + 1) begin qw_wp[qi] = 0; qw_rp[qi] = 0; qr_wp[qi] = 0; qr_rp[qi] = 0; qd_wp[qi] = 0; qd_rp[qi] = 0; end

    // pairing FIFOs of accepted write commands (with the attributed expectation) and write data
    integer     wc_cl [0:WCD-1];
    reg [25:0]  wc_a  [0:WCD-1];
    reg [255:0] wc_d  [0:WCD-1];
    reg [31:0]  wc_m  [0:WCD-1];
    integer     wc_wp = 0, wc_rp = 0;
    reg [255:0] wd_d  [0:WCD-1];
    reg [31:0]  wd_m  [0:WCD-1];
    integer     wd_wp = 0, wd_rp = 0;
    // outstanding reads in command order
    integer     rq_cl   [0:RQD-1];
    reg [25:0]  rq_a    [0:RQD-1];
    reg [255:0] rq_sd   [0:RQD-1];
    reg [31:0]  rq_su   [0:RQD-1];
    reg [255:0] rq_rd   [0:RQD-1];
    integer     rq_wp = 0, rq_sp = 0, rq_rp = 0, rq_cp = 0;
    integer     n_wcmd = 0, n_wdat = 0, ncommit = 0, n_rcmd = 0, n_rret = 0, o_oob = 0, o_oob_prev = 0;

    // ------------------------------------------------------------------ shadow memory (sparse, byte accurate; hash table keyed by DUT-space beat)
    reg [25:0]  sh_key [0:SHN-1];
    reg         sh_use [0:SHN-1];
    reg [255:0] sh_d   [0:SHN-1];
    reg [31:0]  sh_u   [0:SHN-1];                  // bit = byte content unknown (poisoned after reset / aborted traffic)
    integer     sh_n = 0;
    integer     sh_i;
    initial for (sh_i = 0; sh_i < SHN; sh_i = sh_i + 1) sh_use[sh_i] = 1'b0;
    function integer sh_h(input [25:0] k);
        reg [31:0] t;
        begin t = {6'd0, k} * 32'h9E37_79B1; sh_h = (t >> (32 - SHB)) & (SHN - 1); end
    endfunction
    // index of the entry of beat k (or -1); with create=1 a missing entry is allocated
    function integer sh_idx(input [25:0] k, input create);
        integer pr, f;
        begin
            f = sh_h(k); pr = 0;
            while (pr < SHN && sh_use[f] && sh_key[f] != k) begin f = (f + 1) & (SHN - 1); pr = pr + 1; end
            if (pr < SHN && sh_use[f]) sh_idx = f;
            else if (create && pr < SHN) begin
                sh_use[f] = 1'b1; sh_key[f] = k; sh_d[f] = 256'd0; sh_u[f] = 32'd0; sh_n = sh_n + 1; sh_idx = f;
            end else sh_idx = -1;
        end
    endfunction
    task automatic sh_get(input [25:0] k, output [255:0] d, output [31:0] u);
        integer f;
        begin
            if (is_oob(k)) begin d = 256'd0; u = 32'd0; end
            else begin
                f = sh_idx(k, 1'b0);
                if (f >= 0) begin d = sh_d[f]; u = sh_u[f]; end else begin d = 256'd0; u = 32'd0; end
            end
        end
    endtask
    task automatic sh_put(input [25:0] k, input [255:0] d, input [31:0] mnat);
        integer f, b;
        begin
            if (!is_oob(k)) begin
                f = sh_idx(k, 1'b1);
                if (f >= 0) for (b = 0; b < 32; b = b + 1)
                    if (!mnat[b]) begin sh_d[f][8*b +: 8] = d[8*b +: 8]; sh_u[f][b] = 1'b0; end
            end
        end
    endtask
    task automatic sh_poison(input [25:0] k);
        integer f;
        begin
            if (!is_oob(k)) begin f = sh_idx(k, 1'b1); if (f >= 0) sh_u[f] = 32'hFFFF_FFFF; end
        end
    endtask
    // public: logical content of a beat (for scenario code that wants to know what a read must return)
    task automatic peek(input [25:0] k, output [255:0] d, output [31:0] u);
        begin sh_get(k, d, u); end
    endtask

    // ------------------------------------------------------------------ producer API (called by masters, on the clock edge)
    integer dbg_site = 0, dbg_calls = 0;
    task automatic exp_wr_beat(input integer c, input [25:0] beat, input [255:0] data, input [31:0] mnat);
        integer ix;
        begin
            dbg_calls = dbg_calls + 1;
            if (tb_p10_ddr.verbose > 2) $display("DBG %0d exp_wr c=%0d beat=%h t=%0t wp=%0d d0=%h m=%h site=%0d calls=%0d", cyc, c, beat, $time, qw_wp[c], data[31:0], mnat, dbg_site, dbg_calls);
            if (qw_wp[c] - qw_rp[c] >= QD) tb_p10_ddr.ck(`C_EXPQ_OVF, 1'b0);
            else begin
                ix = c * QD + (qw_wp[c] % QD);
                qw_a[ix] = beat; qw_d[ix] = data; qw_m[ix] = mnat;
                qw_wp[c] = qw_wp[c] + 1;
            end
        end
    endtask
    task automatic exp_wr(input integer c, input [31:0] byte_addr, input [255:0] data, input [31:0] mnat);
        begin exp_wr_beat(c, byte_addr[30:5], data, mnat); end
    endtask
    task automatic exp_rd_beat(input integer c, input [25:0] beat);
        begin
            if (qr_wp[c] - qr_rp[c] >= QD) tb_p10_ddr.ck(`C_EXPQ_OVF, 1'b0);
            else begin qr_a[c * QD + (qr_wp[c] % QD)] = beat; qr_wp[c] = qr_wp[c] + 1; end
        end
    endtask
    task automatic exp_rd(input integer c, input [31:0] byte_addr);
        begin exp_rd_beat(c, byte_addr[30:5]); end
    endtask
    // client received one read beat: compare the known bytes with the expectation (pops it)
    task automatic qd_get(input integer c, output [255:0] d, output [31:0] u, output reg ok);
        integer ix;
        begin
            if (qd_wp[c] == qd_rp[c]) begin ok = 1'b0; d = 256'd0; u = 32'hFFFF_FFFF; end
            else begin ix = c * QD + (qd_rp[c] % QD); d = qd_d[ix]; u = qd_u[ix]; qd_rp[c] = qd_rp[c] + 1; ok = 1'b1; end
        end
    endtask
    function bytes_eq(input [255:0] a, input [255:0] b, input [31:0] unk);
        integer k; reg r;
        begin
            r = 1'b1;
            for (k = 0; k < 32; k = k + 1) if (!unk[k] && (a[8*k +: 8] !== b[8*k +: 8])) r = 1'b0;
            bytes_eq = r;
        end
    endfunction
    reg [255:0] dv_d [0:5*QD-1];                                   // beats delivered to the client, waiting for their snapshot
    integer     dv_wp [0:4];
    integer     dv_rp [0:4];
    initial for (qi = 0; qi < 5; qi = qi + 1) begin dv_wp[qi] = 0; dv_rp[qi] = 0; end
    task automatic dv_cmp(input integer c);
        reg [255:0] e, g; reg [31:0] u; integer ix, jx;
        begin
            while (dv_wp[c] != dv_rp[c] && qd_wp[c] != qd_rp[c]) begin
                ix = c * QD + (qd_rp[c] % QD); jx = c * QD + (dv_rp[c] % QD);
                e = qd_d[ix]; u = qd_u[ix]; g = dv_d[jx];
                tb_p10_ddr.ckx(`C_CL_RD_DATA, bytes_eq(g, e, u), {c[7:0], 24'd0, qd_rp[c][31:0]});
                qd_rp[c] = qd_rp[c] + 1; dv_rp[c] = dv_rp[c] + 1;
            end
        end
    endtask
    // the client received one read beat.  It must belong to a requested beat (the DUT may answer early, e.g. forward from a write
    // buffer); its data is compared with the logical content as soon as the observer has the snapshot of that beat
    task automatic dlv_rd(input integer c, input [255:0] data);
        integer outst;
        begin
            outst = (qr_wp[c] - qr_rp[c]) + (qd_wp[c] - qd_rp[c]) - (dv_wp[c] - dv_rp[c]);
            tb_p10_ddr.ckx(`C_CL_RD_EARLY, outst >= 1, c);
            if (outst >= 1) begin
                dv_d[c * QD + (dv_wp[c] % QD)] = data; dv_wp[c] = dv_wp[c] + 1;
                dv_cmp(c);
            end
        end
    endtask
    // drop leftover expectations of one client (aborted / timed-out traffic: the access may or may not have reached the memory)
    task automatic drop_client(input integer c);
        integer i;
        begin
            for (i = qw_rp[c]; i < qw_wp[c]; i = i + 1) sh_poison(qw_a[c * QD + (i % QD)]);
            qw_rp[c] = qw_wp[c]; qr_rp[c] = qr_wp[c]; qd_rp[c] = qd_wp[c]; dv_rp[c] = dv_wp[c];
        end
    endtask

    // ------------------------------------------------------------------ observer: stage 1 capture, stage 2 processing
    reg         e1_wc = 1'b0, e1_rc = 1'b0, e1_wd = 1'b0, e1_rr = 1'b0;
    reg [25:0]  e1_beat = 26'd0;
    reg [255:0] e1_wdata = 256'd0, e1_rdata = 256'd0;
    reg [31:0]  e1_wmask = 32'd0;
    integer     cn_wc = 0, cn_rc = 0, cn_wd = 0, cn_rr = 0, cn_mask_nz = 0;        // stage-1 counters (same edge as the model's own)
    integer     cn_cl_wr [0:4];
    integer     cn_cl_rd [0:4];
    integer     idle_cyc = 0;
    integer     max_cmd_lead = 0, max_dat_lead = 0;
    initial for (qi = 0; qi < 5; qi = qi + 1) begin cn_cl_wr[qi] = 0; cn_cl_rd[qi] = 0; end
    integer     off_r = 0, off_w = 0, off_c = 0;
    integer     bs_bad = 0, bs_oob = 0, bs_misal = 0, bs_end = 0, bs_wco = 0, bs_wdo = 0, bs_mask = 0, bs_wcmd = 0, bs_wdat = 0, bs_wcom = 0, bs_rcmd = 0, bs_rret = 0;

    task automatic attr_wr(input [25:0] a, output integer cl, output reg fnd);
        integer c;
        begin
            fnd = 1'b0; cl = 7;
            for (c = 1; c <= 4; c = c + 1)
                if (!fnd && c != 2)
                    if (qw_rp[c] != qw_wp[c] && qw_a[c * QD + (qw_rp[c] % QD)] == a) begin fnd = 1'b1; cl = c; end
        end
    endtask
    // The native UI carries no client ID. Same-address read requests from
    // different clients may be accepted in either legal arbitration order.
    // Retain the public one-hot grant for each command. Only consult it when
    // independent address/type/in-order expectation matching is ambiguous.
    reg [4:0] granted_order[0:31];
    reg [5:0] granted_wp, granted_rp;
    reg [4:0] e1_grant;
    integer ambiguous_reads = 0;
    always @(posedge clk) begin
        if (!dut_rst_n) begin
            granted_wp <= 0;
            granted_rp <= 0;
            e1_grant <= 0;
        end else begin
            if (|grant_sideband) begin
                if (obs_en && ((grant_sideband & (grant_sideband-5'd1)) != 0 ||
                               (granted_wp-granted_rp) == 6'd32)) tb_p10_ddr.ckf(`C_EXPQ_OVF, 7);
                granted_order[granted_wp[4:0]] <= grant_sideband;
                granted_wp <= granted_wp+1'b1;
            end
            if (d_cmd_en && d_cmd_ready) begin
                e1_grant <= granted_rp==granted_wp ? 0 : granted_order[granted_rp[4:0]];
                granted_rp <= granted_rp+1'b1;
            end
        end
    end

    task automatic attr_rd(input [25:0] a, output integer cl, output reg fnd);
        integer c;
        reg [4:0] candidates;
        begin
            candidates = 0; cl = 7; fnd = 0;
            for (c=0;c<5;c=c+1)
                if (c!=1 && c!=3 && qr_rp[c]!=qr_wp[c] && qr_a[c*QD+(qr_rp[c]%QD)]==a)
                    candidates[c] = 1'b1;
            if ((candidates & (candidates-5'd1)) != 0) begin
                ambiguous_reads = ambiguous_reads+1;
                if ($test$plusargs("BAD_TIE_OWNER"))
                    candidates = candidates & 5'b00010;
                else if ($test$plusargs("REVERSE_TIE_OWNER"))
                    candidates = candidates & ~e1_grant;
                else
                    candidates = candidates & e1_grant;
            end
            if (candidates!=0 && (candidates & (candidates-5'd1))==0)
                for (c=0;c<5;c=c+1) if (candidates[c]) begin fnd=1'b1; cl=c;end
        end
    endtask

    integer pk, ix1;
    reg     okb;
    task automatic cmp_ret;
        begin
            while (rq_cp != rq_sp && rq_cp != rq_rp) begin
                ix1 = rq_cp % RQD;
                if (tb_p10_ddr.verbose > 2) $display("DBG %0d MI rret beat=%h got_d0=%h exp_d0=%h", cyc, rq_a[ix1], rq_rd[ix1][31:0], rq_sd[ix1][31:0]);
                tb_p10_ddr.ckx(`C_MI_RD_RET, bytes_eq(rq_rd[ix1], rq_sd[ix1], rq_su[ix1]), {rq_cl[ix1], 5'd0, rq_a[ix1]});
                rq_cp = rq_cp + 1;
            end
        end
    endtask
    // logical memory: writes are applied to the shadow in COMMAND order with the master's intended data (read after write to the same
    // beat must return it: RAW rule of the arbiter); the observed data of the pair is only compared with the intention
    task automatic pair_all;
        integer ci, di, b;
        begin
            while (wc_wp != wc_rp && wd_wp != wd_rp) begin
                ci = wc_rp % WCD; di = wd_rp % WCD;
                if (wc_cl[ci] != 7) begin
                    tb_p10_ddr.ckx(`C_MI_WR_MASK, wd_m[di] === wc_m[ci], {wc_cl[ci], 5'd0, wc_a[ci]});
                    okb = 1'b1;
                    for (b = 0; b < 32; b = b + 1) if (!wc_m[ci][b] && wd_d[di][8*b +: 8] !== wc_d[ci][8*b +: 8]) okb = 1'b0;
                    tb_p10_ddr.ckx(`C_MI_WR_DATA, okb, {wc_cl[ci], 5'd0, wc_a[ci]});
                end
                if (is_oob(wc_a[ci])) o_oob = o_oob + 1;
                wc_rp = wc_rp + 1; wd_rp = wd_rp + 1; ncommit = ncommit + 1;
            end
        end
    endtask
    task automatic proc_wc;
        integer cl, ix; reg fnd;
        begin
            attr_wr(e1_beat, cl, fnd);
            if (tb_p10_ddr.verbose > 2) $display("DBG %0d MI wcmd beat=%h cl=%0d fnd=%b d0=%h m=%h", cyc, e1_beat, cl, fnd, qw_d[cl * QD + (qw_rp[cl] % QD)][31:0], qw_m[cl * QD + (qw_rp[cl] % QD)]);
            tb_p10_ddr.ckx(`C_MI_WR_ATTR, fnd, e1_beat);
            if (!fnd && tb_p10_ddr.verbose > 1) $display("DBG unattributed write beat=%h q1=%0d/%0d h1=%h q3=%0d/%0d h3=%h q4=%0d/%0d t=%0t", e1_beat, qw_wp[1]-qw_rp[1], qw_wp[1], qw_a[1*QD + (qw_rp[1] % QD)], qw_wp[3]-qw_rp[3], qw_wp[3], qw_a[3*QD + (qw_rp[3] % QD)], qw_wp[4]-qw_rp[4], qw_wp[4], $time);
            ix = wc_wp % WCD;
            wc_cl[ix] = cl; wc_a[ix] = e1_beat;
            if (fnd) begin
                wc_d[ix] = qw_d[cl * QD + (qw_rp[cl] % QD)]; wc_m[ix] = qw_m[cl * QD + (qw_rp[cl] % QD)];
                qw_rp[cl] = qw_rp[cl] + 1; cn_cl_wr[cl] = cn_cl_wr[cl] + 1;
                sh_put(e1_beat, wc_d[ix], wc_m[ix]);
            end else begin
                wc_d[ix] = 256'd0; wc_m[ix] = 32'd0;
                sh_poison(e1_beat);                                                // an unexpected write changed the memory: content unknown
            end
            if (wc_wp - wc_rp >= WCD - 1) tb_p10_ddr.ck(`C_EXPQ_OVF, 1'b0);
            wc_wp = wc_wp + 1; n_wcmd = n_wcmd + 1;
            if (e1_beat < OOB_BEAT && e1_beat >= 26'h2000 && e1_beat < 26'hA000 && xl_en) tb_p10_ddr.ck(`C_TB_ALIAS, 1'b0);
            pair_all;
        end
    endtask
    task automatic proc_wd;
        integer ix;
        begin
            ix = wd_wp % WCD;
            wd_d[ix] = e1_wdata; wd_m[ix] = e1_wmask;
            if (wd_wp - wd_rp >= WCD - 1) tb_p10_ddr.ck(`C_EXPQ_OVF, 1'b0);
            wd_wp = wd_wp + 1; n_wdat = n_wdat + 1;
            pair_all;
        end
    endtask
    task automatic proc_rc;
        integer cl, ix; reg fnd; reg [255:0] sd_t; reg [31:0] su_t;
        begin
            attr_rd(e1_beat, cl, fnd);
            tb_p10_ddr.ckx(`C_MI_RD_ATTR, fnd, e1_beat);
            ix = rq_wp % RQD;
            if (rq_wp - rq_cp >= RQD - 1) tb_p10_ddr.ck(`C_EXPQ_OVF, 1'b0);
            rq_cl[ix] = cl; rq_a[ix] = e1_beat;
            sh_get(e1_beat, sd_t, su_t);                                         // the content this read must see (command order)
            rq_sd[ix] = sd_t; rq_su[ix] = su_t;
            if (fnd) begin
                qr_rp[cl] = qr_rp[cl] + 1; cn_cl_rd[cl] = cn_cl_rd[cl] + 1;
                qd_d[cl * QD + (qd_wp[cl] % QD)] = rq_sd[ix]; qd_u[cl * QD + (qd_wp[cl] % QD)] = rq_su[ix]; qd_wp[cl] = qd_wp[cl] + 1;
                dv_cmp(cl);
            end
            if (tb_p10_ddr.verbose > 2) $display("DBG %0d MI rcmd beat=%h cl=%0d snap_d0=%h unk=%h", cyc, e1_beat, cl, rq_sd[ix][31:0], rq_su[ix]);
            rq_wp = rq_wp + 1; rq_sp = rq_wp; n_rcmd = n_rcmd + 1;
            if (is_oob(e1_beat)) o_oob = o_oob + 1;
            if (e1_beat < OOB_BEAT && e1_beat >= 26'h2000 && e1_beat < 26'hA000 && xl_en) tb_p10_ddr.ck(`C_TB_ALIAS, 1'b0);
            cmp_ret;
        end
    endtask
    task automatic proc_rr;
        begin
            n_rret = n_rret + 1;
            if (rq_rp == rq_wp) tb_p10_ddr.ck(`C_MI_RD_NOCMD, 1'b0);
            else begin rq_rd[rq_rp % RQD] = e1_rdata; rq_rp = rq_rp + 1; end
            cmp_ret;
        end
    endtask

    // protocol memory
    reg [2:0]   p_cmd = 3'd0;
    reg [28:0]  p_addr = 29'd0;
    reg [255:0] p_wd = 256'd0;
    reg [31:0]  p_wm = 32'd0;
    integer     rst_low = 0;
    always @(posedge clk) begin
        // ---------------- stage 2: events captured at the previous edge
        if (e1_wc) proc_wc;
        if (e1_wd) proc_wd;
        if (e1_rc) proc_rc;
        if (e1_rr) proc_rr;
        // ---------------- stage 0: protocol rules on the signals the model sees
        if (obs_en) begin
            if ((^{m_cmd_en, m_wen, s_wend, s_burst}) === 1'bx) tb_p10_ddr.ckf(`C_MI_CTRL_X, 1);
            if (m_cmd_en === 1'b1) begin
                if ((^{m_cmd, m_a_dut}) === 1'bx) tb_p10_ddr.ckf(`C_MI_CTRL_X, 2);
                else begin
                    if (m_cmd[2:1] != 2'b00)               tb_p10_ddr.ckf(`C_MI_CMD_CODE, m_cmd);
                    if (m_a_dut[2:0] != 3'b000)            tb_p10_ddr.ckf(`C_MI_ADDR_ALIGN, m_a_dut);
                    if (m_a_dut[28] && !allow_hi)          tb_p10_ddr.ckf(`C_MI_ADDR_RANGE, m_a_dut);
                end
            end
            if (m_wen === 1'b1) begin
                if ((^{s_wdata, s_wmask}) === 1'bx) tb_p10_ddr.ckf(`C_MI_CTRL_X, 3);
            end
            if (s_burst !== 1'b1) tb_p10_ddr.ckf(`C_MI_BURST, 0);
            if (m_wen !== m_wend) tb_p10_ddr.ckf(`C_MI_END_EQ, {m_wen, m_wend});
            if (p_cpend && (m_cmd_en !== 1'b1 || m_cmd !== p_cmd || m_a_dut !== p_addr)) tb_p10_ddr.ckf(`C_MI_CMD_HOLD, m_a_dut);
            if (p_dpend && (m_wen !== 1'b1 || s_wdata !== p_wd || s_wmask !== p_wm)) tb_p10_ddr.ckf(`C_MI_DAT_HOLD, 0);
        end
        p_cpend <= obs_en && (m_cmd_en === 1'b1) && !r_cmd_ready; p_cmd <= m_cmd; p_addr <= m_a_dut;
        p_dpend <= obs_en && (m_wen === 1'b1) && !r_wr_data_rdy;   p_wd <= s_wdata; p_wm <= s_wmask;
        if (!dut_rst_n) rst_low <= rst_low + 1; else rst_low <= 0;
        if (!dut_rst_n && rst_low >= 3 && (m_cmd_en === 1'b1 || m_wen === 1'b1)) tb_p10_ddr.ckf(`C_MI_IDLE_RESET, 0);
        // ---------------- stage 1: capture what the model accepted at this edge
        e1_wc <= acc_cmd && (m_cmd == 3'b000);
        e1_rc <= acc_cmd && (m_cmd == 3'b001);
        e1_beat <= m_a_dut[28:3];
        e1_wd <= acc_dat; e1_wdata <= s_wdata; e1_wmask <= s_wmask;
        e1_rr <= d_rd_data_valid; e1_rdata <= d_rd_data;
        if (acc_cmd && m_cmd == 3'b000) cn_wc = cn_wc + 1;
        if (acc_cmd && m_cmd == 3'b001) cn_rc = cn_rc + 1;
        if (acc_dat) begin cn_wd = cn_wd + 1; if (s_wmask != 32'd0) cn_mask_nz = cn_mask_nz + 1; end
        if (d_rd_data_valid) cn_rr = cn_rr + 1;
        if (cn_wc - cn_wd > max_cmd_lead) max_cmd_lead = cn_wc - cn_wd;
        if (cn_wd - cn_wc > max_dat_lead) max_dat_lead = cn_wd - cn_wc;
        if (acc_cmd || acc_dat || d_rd_data_valid || (m_cmd_en === 1'b1) || (m_wen === 1'b1)) idle_cyc <= 0; else idle_cyc <= idle_cyc + 1;
    end

    // ------------------------------------------------------------------ checkpoints
    task automatic flush_all;
        integer c, i;
        begin
            for (c = 1; c <= 4; c = c + 1) begin
                for (i = qw_rp[c]; i < qw_wp[c]; i = i + 1) sh_poison(qw_a[c * QD + (i % QD)]);
                qw_rp[c] = qw_wp[c];
            end
            for (i = wc_rp; i < wc_wp; i = i + 1) sh_poison(wc_a[i % WCD]);
            wc_rp = wc_wp; wd_rp = wd_wp;
            for (c = 0; c < 5; c = c + 1) begin qr_rp[c] = qr_wp[c]; qd_rp[c] = qd_wp[c]; dv_rp[c] = dv_wp[c]; end
            rq_sp = rq_wp; rq_rp = rq_wp; rq_cp = rq_wp;
            ncommit = n_wcmd; n_wdat = n_wcmd;
            e1_wc <= 1'b0; e1_rc <= 1'b0; e1_wd <= 1'b0; e1_rr <= 1'b0;
            p_cpend <= 1'b0; p_dpend <= 1'b0;
            resync;
        end
    endtask
    task automatic resync;                                  // model counters are cumulative: re-base them on the observer's counters
        begin
            bs_bad  = u_model.n_bad_cmd; bs_oob = u_model.n_oob - o_oob; bs_misal = u_model.n_misal; bs_end = u_model.n_end_bad;
            bs_wco  = u_model.n_wc_over; bs_wdo = u_model.n_wd_over;
            bs_mask = u_model.n_mask_nz - cn_mask_nz; bs_wcmd = u_model.n_wr_cmd - cn_wc; bs_wdat = u_model.n_wr_dat - cn_wd;
            bs_wcom = u_model.n_wr_commit - ncommit; bs_rcmd = u_model.n_rd_cmd - cn_rc; bs_rret = u_model.n_rd_ret - cn_rr;
            off_r = cn_rc - cn_rr; off_w = cn_wc - cn_wd; off_c = cn_wc - u_model.n_wr_commit;
        end
    endtask
    // closure: every request answered exactly once, nothing left in any queue
    task automatic chk_closed(input integer tag);
        integer c; reg ok;
        begin
            ok = 1'b1;
            for (c = 0; c < 5; c = c + 1) begin
                if (qw_wp[c] != qw_rp[c]) ok = 1'b0;
                if (qr_wp[c] != qr_rp[c]) ok = 1'b0;
                if (qd_wp[c] != qd_rp[c]) ok = 1'b0;
                if (dv_wp[c] != dv_rp[c]) ok = 1'b0;
            end
            if (wc_wp != wc_rp || wd_wp != wd_rp) ok = 1'b0;
            if (rq_wp != rq_cp || rq_sp != rq_wp || rq_rp != rq_wp) ok = 1'b0;
            if (n_wcmd != n_wdat) ok = 1'b0;
            tb_p10_ddr.ckx(`C_MI_CLOSE, ok, {tag[15:0], 4'd0, qw_wp[1][11:0], 4'd0, qw_wp[3][11:0], 4'd0, qw_wp[4][11:0]});
        end
    endtask
    // model counters against the observer (exp_extra_oob = accesses to the out-of-range area the scenario made on purpose)
    task automatic model_check(input integer tag, input integer exp_oob);
        reg ok;
        begin
            tb_p10_ddr.ckx(`C_MI_MODEL_CNT, (u_model.n_bad_cmd - bs_bad) == 0, {tag[15:0], 16'd1});
            tb_p10_ddr.ckx(`C_MI_MODEL_CNT, (u_model.n_misal   - bs_misal) == 0, {tag[15:0], 16'd2});
            tb_p10_ddr.ckx(`C_MI_MODEL_CNT, (u_model.n_end_bad - bs_end) == 0, {tag[15:0], 16'd3});
            tb_p10_ddr.ckx(`C_MI_SKEW_OVF,  (u_model.n_wc_over - bs_wco) == 0 && (u_model.n_wd_over - bs_wdo) == 0, {tag[15:0], 16'd4});
            tb_p10_ddr.ckx(`C_MI_MODEL_CNT, (u_model.n_oob - bs_oob) == o_oob, {tag[15:0], u_model.n_oob[7:0] - bs_oob[7:0], 8'd5});
            tb_p10_ddr.ckx(`C_M_OOB, (o_oob - o_oob_prev) == exp_oob, {tag[15:0], 16'd0, o_oob - o_oob_prev});
            o_oob_prev = o_oob;
            tb_p10_ddr.ckx(`C_MI_MODEL_CNT, (u_model.n_mask_nz - bs_mask) == cn_mask_nz, {tag[15:0], 16'd6});
            tb_p10_ddr.ckx(`C_MI_MODEL_CNT, (u_model.n_wr_cmd - bs_wcmd) == cn_wc && (u_model.n_wr_dat - bs_wdat) == cn_wd, {tag[15:0], 16'd7});
            tb_p10_ddr.ckx(`C_MI_MODEL_CNT, (u_model.n_rd_cmd - bs_rcmd) == cn_rc, {tag[15:0], 16'd8});
        end
    endtask
    // all issued reads returned, all accepted writes committed (call when the scenario is quiet)
    task automatic chk_balance(input integer tag);
        begin
            tb_p10_ddr.ckx(`C_MI_CLOSE, ((cn_rc - cn_rr) == off_r) && ((cn_wc - cn_wd) == off_w) && (cn_wc - u_model.n_wr_commit) == off_c, {tag[15:0], 16'hBA1A});
        end
    endtask
    task automatic wait_quiet(input integer n);
        integer guard;
        begin
            guard = 0;
            while (idle_cyc < n && guard < 2000000) begin @(posedge clk); guard = guard + 1; end
        end
    endtask
    // plain accessors for the benches
    function integer pend_reads;  input dummy; begin pend_reads = rq_wp - rq_cp; end endfunction
    function integer pend_writes; input dummy; begin pend_writes = wc_wp - wc_rp + (qw_wp[1] - qw_rp[1]) + (qw_wp[3] - qw_rp[3]) + (qw_wp[4] - qw_rp[4]); end endfunction
endmodule

// ============================================================================================================================
// p10n_benchA : eits_p10_ddr_subsys + env (native model + observer) + masters + monitors
// ============================================================================================================================
module p10n_benchA (
    input wire clk,
    input wire hclk
);
    // ------------------------------------------------------------------ resets and observer arming
    reg rst_n   = 1'b0;                                // DUT, clk domain
    reg hresetn = 1'b0;                                // DUT, AHB side
    reg arst_n  = 1'b0;                                // model (DDR3 calibration), asynchronous
    reg obs_en  = 1'b0;
    reg vm_rst_n = 1'b0;                               // VFB behavioural model reset
    reg abort_all = 1'b0;                              // masters give up what they are doing (reset in the middle of traffic)
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    integer seed_i;
    initial seed_i = tb_p10_ddr.seed;

    function [31:0] xs(input [31:0] s);
        reg [31:0] t;
        begin t = s ^ (s << 13); t = t ^ (t >> 17); t = t ^ (t << 5); xs = t; end
    endfunction
    // 256-bit pseudo random word from a 32-bit state (state advanced 8 times)
    task automatic nxt256(inout [31:0] s, output [255:0] d);
        integer k;
        begin
            for (k = 0; k < 8; k = k + 1) begin s = xs(s); d[32*k +: 32] = s; end
        end
    endtask

    // ------------------------------------------------------------------ DUT port signals
    wire         vfb_cmd_en, vfb_wr_data_en;
    wire [2:0]   vfb_cmd;
    wire [28:0]  vfb_addr;
    wire [255:0] vfb_wr_data;
    wire [31:0]  vfb_wr_data_mask;
    wire         vfb_cmd_ready, vfb_wr_data_rdy, vfb_rd_data_valid_dut, vfb_rd_data_end_dut;
    wire [255:0] vfb_rd_data_dut;
    wire         vfb_rd_data_valid, vfb_rd_data_end;
    wire [255:0] vfb_rd_data;

    reg          dma_desc_we = 1'b0;
    reg  [7:0]   dma_desc_idx = 8'd0;
    reg  [63:0]  dma_desc_data = 64'd0;
    reg          dma_start_valid = 1'b0, dma_start_ch = 1'b0;
    reg  [7:0]   dma_start_idx = 8'd0;
    wire         dma_ld_valid_dut, dma_ld_last_dut, dma_st_ready;
    wire [255:0] dma_ld_data_dut;
    reg          dma_ld_ready = 1'b1;
    reg          dma_st_valid = 1'b0;
    reg  [255:0] dma_st_data = 256'd0;
    wire         dma_ch2_busy, dma_ch2_done, dma_ch2_error, dma_ch3_busy, dma_ch3_done, dma_ch3_error, dma_irq_done, dma_irq_error;
    wire [31:0]  dma_status;
    wire         dma_ld_valid, dma_ld_last;
    wire [255:0] dma_ld_data;

    reg          hsel = 1'b0, hwrite = 1'b0;
    reg  [31:0]  haddr = 32'd0;
    reg  [1:0]   htrans = 2'd0;
    reg  [2:0]   hsize = 3'd0, hburst = 3'd0;
    reg  [3:0]   hprot = 4'd0;
    reg  [63:0]  hwdata = 64'd0;
    wire [63:0]  hrdata_dut, hrdata;
    wire         hready_dut, hresp_dut, hready, hresp;

    wire [2:0]   mi_cmd;
    wire         mi_cmd_en, mi_cmd_ready, mi_wr_data_rdy, mi_wr_data_en, mi_wr_data_end, mi_rd_data_valid, mi_rd_data_end, mi_burst;
    wire [28:0]  mi_addr;
    wire [255:0] mi_wr_data, mi_rd_data;
    wire [31:0]  mi_wr_data_mask;
    wire [4:0]   client_busy, err;
    wire [39:0]  client_credit;

    eits_p10_ddr_subsys dut (
        .clk(clk), .rst_n(rst_n),
        .vfb_cmd_en(vfb_cmd_en), .vfb_cmd_ready(vfb_cmd_ready), .vfb_cmd(vfb_cmd), .vfb_addr(vfb_addr),
        .vfb_wr_data_en(vfb_wr_data_en), .vfb_wr_data_rdy(vfb_wr_data_rdy), .vfb_wr_data(vfb_wr_data), .vfb_wr_data_mask(vfb_wr_data_mask),
        .vfb_rd_data_valid(vfb_rd_data_valid_dut), .vfb_rd_data(vfb_rd_data_dut), .vfb_rd_data_end(vfb_rd_data_end_dut),
        .dma_desc_we(dma_desc_we), .dma_desc_idx(dma_desc_idx), .dma_desc_data(dma_desc_data),
        .dma_start_valid(dma_start_valid), .dma_start_ch(dma_start_ch), .dma_start_idx(dma_start_idx),
        .dma_ld_valid(dma_ld_valid_dut), .dma_ld_ready(dma_ld_ready), .dma_ld_data(dma_ld_data_dut), .dma_ld_last(dma_ld_last_dut),
        .dma_st_valid(dma_st_valid), .dma_st_ready(dma_st_ready), .dma_st_data(dma_st_data),
        .dma_ch2_busy(dma_ch2_busy), .dma_ch2_done(dma_ch2_done), .dma_ch2_error(dma_ch2_error),
        .dma_ch3_busy(dma_ch3_busy), .dma_ch3_done(dma_ch3_done), .dma_ch3_error(dma_ch3_error),
        .dma_irq_done(dma_irq_done), .dma_irq_error(dma_irq_error), .dma_status(dma_status),
        .hclk(hclk), .hresetn(hresetn), .hsel(hsel), .haddr(haddr), .htrans(htrans), .hwrite(hwrite), .hsize(hsize),
        .hburst(hburst), .hprot(hprot), .hwdata(hwdata), .hrdata(hrdata_dut), .hready(hready_dut), .hresp(hresp_dut),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr), .mi_cmd_ready(mi_cmd_ready), .mi_wr_data_rdy(mi_wr_data_rdy),
        .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en), .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end), .mi_burst(mi_burst),
        .client_busy(client_busy), .client_credit(client_credit), .err(err));

    p10n_env env (.grant_sideband(dut.u_arb.grant),
        .clk(clk), .arst_n(arst_n), .dut_rst_n(rst_n), .obs_en(obs_en),
        .d_cmd(mi_cmd), .d_cmd_en(mi_cmd_en), .d_addr(mi_addr), .d_cmd_ready(mi_cmd_ready),
        .d_wr_data_rdy(mi_wr_data_rdy), .d_wr_data(mi_wr_data), .d_wr_data_en(mi_wr_data_en), .d_wr_data_end(mi_wr_data_end),
        .d_wr_data_mask(mi_wr_data_mask), .d_rd_data(mi_rd_data), .d_rd_data_valid(mi_rd_data_valid), .d_rd_data_end(mi_rd_data_end),
        .d_burst(mi_burst));

    // ------------------------------------------------------------------ client-side injection shims (black box faults on the DUT outputs)
    // cinj: 1 VFB read data bit, 2 hrdata halves swapped, 3 DMA read data bit, 4 DMA last shifted, 5 hresp inverted once, 6 VFB rd_data_end low
    reg [7:0] cinj = 8'd0;
    integer   cinj_a = 0;
    integer   n_vrd = 0, n_dld = 0, n_hrd = 0;
    assign vfb_rd_data_valid = vfb_rd_data_valid_dut;
    assign vfb_rd_data = (cinj == 8'd1 && vfb_rd_data_valid_dut && n_vrd == cinj_a) ? (vfb_rd_data_dut ^ (256'd1 << 131)) : vfb_rd_data_dut;
    assign vfb_rd_data_end = (cinj == 8'd6) ? 1'b0 : vfb_rd_data_end_dut;
    assign dma_ld_valid = dma_ld_valid_dut;
    assign dma_ld_data = (cinj == 8'd3 && dma_ld_valid_dut && n_dld == cinj_a) ? (dma_ld_data_dut ^ (256'd1 << 200)) : dma_ld_data_dut;
    assign dma_ld_last = (cinj == 8'd4 && n_dld >= cinj_a) ? ~dma_ld_last_dut : dma_ld_last_dut;
    assign hrdata = (cinj == 8'd2 && hready_dut && !hresp_dut) ? {hrdata_dut[31:0], hrdata_dut[63:32]} : hrdata_dut;
    assign hready = hready_dut;
    assign hresp = hresp_dut;
    always @(posedge clk) begin
        if (vfb_rd_data_valid_dut) n_vrd <= n_vrd + 1;
        if (dma_ld_valid_dut && dma_ld_ready) n_dld <= n_dld + 1;
    end


    // ============================================================================================================================
    // VFB port source: synthetic native-UI master (sv_*) or the unmodified vfb_behav_model (vm_*), selected by vsel
    // ============================================================================================================================
    reg          vsel = 1'b0;                          // 0 synthetic, 1 VFB behavioural model
    reg          sv_cen = 1'b0, sv_wen = 1'b0;
    reg  [2:0]   sv_cmd = 3'd0;
    reg  [28:0]  sv_addr = 29'd0;
    reg  [255:0] sv_wdata = 256'd0;
    reg  [31:0]  sv_wmask = 32'd0;
    wire         vm_cmd_en, vm_wen, vm_wend;
    wire [2:0]   vm_cmd;
    wire [28:0]  vm_addr;
    wire [255:0] vm_wdata;
    wire [31:0]  vm_wmask;
    assign vfb_cmd_en       = vsel ? vm_cmd_en : sv_cen;
    assign vfb_cmd          = vsel ? vm_cmd    : sv_cmd;
    assign vfb_addr         = vsel ? vm_addr   : sv_addr;
    assign vfb_wr_data_en   = vsel ? vm_wen    : sv_wen;
    assign vfb_wr_data      = vsel ? vm_wdata  : sv_wdata;
    assign vfb_wr_data_mask = vsel ? vm_wmask  : sv_wmask;

    // ------------------------------------------------------------------ synthetic master configuration
    reg          sv_run = 1'b0;
    integer      sv_left = 0;                          // ops still to generate (-1 = unlimited)
    integer      sv_wr_pct = 50;                       // % of writes
    integer      sv_cgap = 0, sv_dgap = 0;             // % chance to idle a cycle instead of presenting
    integer      sv_skew = 0;                          // command may lead the data (and vice versa) by this many beats
    integer      sv_mask_sel = 0;                      // 0 none, 1 random, 2 single byte written, 3 single byte masked, 4 all masked, 5 mix
    integer      sv_seq = 30;                          // % chance to continue sequentially
    integer      sv_wlo = 0, sv_wn = 256;              // window base beat / size in beats (power of two)
    integer      sv_ops_gen = 0, sv_ops_acc = 0, sv_wr_ops = 0, sv_rd_ops = 0;
    localparam integer SQ = 32;
    reg  [2:0]   sc_code [0:SQ-1];                    // 0 write, 1 read, others = invalid codes (G1)
    reg  [25:0]  sc_a  [0:SQ-1];
    integer      sc_wp = 0, sc_rp = 0;
    reg  [255:0] sd_d  [0:SQ-1];
    reg  [31:0]  sd_m  [0:SQ-1];
    integer      sd_wp = 0, sd_rp = 0;
    integer      sv_nwc = 0, sv_nwd = 0;               // accepted write commands / data beats (skew rule)
    reg  [31:0]  r_sv = 32'h1357_9BDF;
    reg  [25:0]  sv_last_a = 26'd0;
    reg  [255:0] sv_tmpd;
    reg  [31:0]  sv_tmpm;
    reg          sv_acc_c, sv_acc_d, sv_busy_c, sv_busy_d, sv_okc, sv_okd, sv_iswr;
    integer      sv_pick;
    function [31:0] mk_mask(input integer sel, input [31:0] r1, input [31:0] r2);
        integer s;
        begin
            s = sel;
            if (sel == 5) s = 1 + (r2[15:8] % 4);
            case (s)
                1: mk_mask = r1;
                2: mk_mask = ~(32'd1 << (r1[4:0]));
                3: mk_mask = (32'd1 << (r1[4:0]));
                4: mk_mask = 32'hFFFF_FFFF;
                default: mk_mask = 32'd0;
            endcase
        end
    endfunction
    always @(posedge clk) begin
        if (!rst_n) begin
            sv_cen <= 1'b0; sv_wen <= 1'b0; sc_wp = 0; sc_rp = 0; sd_wp = 0; sd_rp = 0; sv_nwc = 0; sv_nwd = 0;
        end else begin
            // ---- acceptance at this edge (pre-edge values)
            sv_acc_c = sv_cen && vfb_cmd_ready;
            sv_acc_d = sv_wen && vfb_wr_data_rdy;
            if (sv_acc_c) begin
                if (sv_cmd == 3'b000) sv_nwc = sv_nwc + 1;
                sc_rp = sc_rp + 1; sv_ops_acc = sv_ops_acc + 1;
            end
            if (sv_acc_d) begin sv_nwd = sv_nwd + 1; sd_rp = sd_rp + 1; end
            sv_busy_c = sv_cen && !vfb_cmd_ready;
            sv_busy_d = sv_wen && !vfb_wr_data_rdy;
            // ---- generate one op per cycle while there is room
            if (sv_run && sv_left != 0 && (sc_wp - sc_rp) < 16) begin
                r_sv = xs(r_sv);
                sv_iswr = ((r_sv[15:8] % 100) < sv_wr_pct);
                r_sv = xs(r_sv);
                if ((r_sv[15:8] % 100) < sv_seq) sv_last_a = sv_last_a + 26'd1;
                else begin r_sv = xs(r_sv); sv_last_a = sv_wlo + (r_sv[25:0] & (sv_wn - 1)); end
                if (sv_last_a < sv_wlo || sv_last_a >= sv_wlo + sv_wn) sv_last_a = sv_wlo;
                sc_code[sc_wp % SQ] = sv_iswr ? 3'b000 : 3'b001; sc_a[sc_wp % SQ] = sv_last_a; sc_wp = sc_wp + 1; sv_ops_gen = sv_ops_gen + 1;
                if (sv_iswr) begin
                    nxt256(r_sv, sv_tmpd);
                    r_sv = xs(r_sv); sv_tmpm = mk_mask(sv_mask_sel, r_sv, xs(r_sv));
                    sd_d[sd_wp % SQ] = sv_tmpd; sd_m[sd_wp % SQ] = sv_tmpm; sd_wp = sd_wp + 1; sv_wr_ops = sv_wr_ops + 1;
                end else sv_rd_ops = sv_rd_ops + 1;
                if (sv_left > 0) sv_left = sv_left - 1;
            end
            // ---- command channel
            if (!sv_busy_c) begin
                r_sv = xs(r_sv);
                sv_okc = (sc_rp != sc_wp) && ((r_sv[15:8] % 100) >= sv_cgap);
                if (sv_okc && sc_code[sc_rp % SQ] == 3'b000 && sv_nwc > sv_nwd + sv_skew) sv_okc = 1'b0;      // command may not lead by more than the skew
                if (sv_okc) begin
                    sv_cen <= 1'b1; sv_cmd <= sc_code[sc_rp % SQ]; sv_addr <= {sc_a[sc_rp % SQ], 3'b000};
                end else sv_cen <= 1'b0;
            end
            // ---- data channel
            if (!sv_busy_d) begin
                r_sv = xs(r_sv);
                sv_okd = (sd_rp != sd_wp) && ((r_sv[15:8] % 100) >= sv_dgap);
                if (sv_okd && sv_nwd > sv_nwc + sv_skew) sv_okd = 1'b0;
                if (sv_okd) begin sv_wen <= 1'b1; sv_wdata <= sd_d[sd_rp % SQ]; sv_wmask <= sd_m[sd_rp % SQ]; end
                else sv_wen <= 1'b0;
            end
        end
    end
    // forced op (no data): used for invalid command codes
    task automatic sv_push_cmd(input [2:0] code, input [25:0] beat);
        begin
            while ((sc_wp - sc_rp) >= SQ - 2) @(posedge clk);
            sc_code[sc_wp % SQ] = code; sc_a[sc_wp % SQ] = beat; sc_wp = sc_wp + 1;
        end
    endtask
    function sv_idle(input dummy);
        begin sv_idle = (sv_left == 0) && (sc_rp == sc_wp) && (sd_rp == sd_wp) && !sv_cen && !sv_wen; end
    endfunction

    // ============================================================================================================================
    // VFB-side monitor: registers the masters' requests (as accepted by the DUT) with the observer, checks the read data delivery
    // ============================================================================================================================
    localparam integer VQ = 64;
    reg  [28:0]  vw_a [0:VQ-1];
    integer      vw_wp = 0, vw_rp = 0;
    reg  [255:0] vq_d [0:VQ-1];
    reg  [31:0]  vq_m [0:VQ-1];
    integer      vq_wp = 0, vq_rp = 0;
    integer      v_ts [0:255];
    integer      v_ts_wp = 0, v_ts_rp = 0;
    integer      n_vbad_acc = 0, n_vrd_acc = 0, n_vwc_acc = 0, n_vwd_acc = 0, n_vrd_dlv = 0;
    reg          vmon_en = 1'b1;
    integer      vm_lat;
    always @(posedge clk) begin
        if (rst_n && vmon_en) begin
            if (vfb_cmd_en === 1'b1 && vfb_cmd_ready === 1'b1) begin
                if (vfb_cmd == 3'b000) begin
                    if (tb_p10_ddr.verbose > 2) $display("DBG %0d VFB wcmd accepted beat=%h", cyc, vfb_addr[28:3]);
                    vw_a[vw_wp % VQ] = vfb_addr; vw_wp = vw_wp + 1; n_vwc_acc = n_vwc_acc + 1;
                end else if (vfb_cmd == 3'b001) begin
                    env.exp_rd_beat(0, vfb_addr[28:3]); n_vrd_acc = n_vrd_acc + 1;
                    v_ts[v_ts_wp % 256] = cyc; v_ts_wp = v_ts_wp + 1;
                end else n_vbad_acc = n_vbad_acc + 1;
            end
            if (vfb_wr_data_en === 1'b1 && vfb_wr_data_rdy === 1'b1) begin
                vq_d[vq_wp % VQ] = vfb_wr_data; vq_m[vq_wp % VQ] = vfb_wr_data_mask; vq_wp = vq_wp + 1; n_vwd_acc = n_vwd_acc + 1;
            end
            while (vw_wp != vw_rp && vq_wp != vq_rp) begin
                if (tb_p10_ddr.verbose > 2) $display("DBG %0d pair vw %0d/%0d vq %0d/%0d t=%0t", cyc, vw_rp, vw_wp, vq_rp, vq_wp, $time);
                env.dbg_site = 1; env.exp_wr_beat(1, vw_a[vw_rp % VQ][28:3], vq_d[vq_rp % VQ], vq_m[vq_rp % VQ]); env.dbg_site = 0;
                vw_rp = vw_rp + 1; vq_rp = vq_rp + 1;
                if (tb_p10_ddr.verbose > 2) $display("DBG %0d iter done vw_rp=%0d vq_rp=%0d", cyc, vw_rp, vq_rp);
            end
            if (vfb_rd_data_valid === 1'b1) begin
                env.dlv_rd(0, vfb_rd_data); n_vrd_dlv = n_vrd_dlv + 1;
                if (v_ts_rp != v_ts_wp) begin vm_lat = cyc - v_ts[v_ts_rp % 256]; v_ts_rp = v_ts_rp + 1; hist_add(0, vm_lat); end
            end
            if (vfb_rd_data_end !== vfb_rd_data_valid) tb_p10_ddr.ckf(`C_CL_RD_END, 0);
        end
    end
    task automatic vmon_flush;
        begin vw_rp = vw_wp; vq_rp = vq_wp; v_ts_rp = v_ts_wp; end
    endtask


    // ============================================================================================================================
    // DMA masters (clients 2 and 3 through the descriptor/stream interface of the subsystem)
    // ============================================================================================================================
    // camera FIFO storage (G5) and the stream source selector: declared here because the stream producer below uses them
    localparam integer CFD = 2048;
    reg  [255:0] cf_d [0:CFD-1];
    integer      cf_wp = 0, cf_rp = 0, cf_max = 0, cf_ovf = 0, cf_beats_in = 0;
    reg          st_cam = 1'b0;
    integer      cam_wait = 0, cam_wait_max = 0;
    reg  [31:0] dt_a [0:255];
    reg  [15:0] dt_l [0:255];
    reg  [7:0]  dt_f [0:255];
    reg  [7:0]  dt_n [0:255];
    integer     ti;
    initial for (ti = 0; ti < 256; ti = ti + 1) begin dt_a[ti] = 0; dt_l[ti] = 0; dt_f[ti] = 0; dt_n[ti] = 8'hFF; end
    reg         dlock = 1'b0;                          // one user of the descriptor-write / start pins at a time

    task automatic dma_prog(input [7:0] idx, input [31:0] a, input [15:0] len, input [7:0] flags, input [7:0] nxt);
        begin
            while (dlock) @(posedge clk);
            dlock = 1'b1;
            dt_a[idx] = a; dt_l[idx] = len; dt_f[idx] = flags; dt_n[idx] = nxt;
            @(posedge clk); #1; dma_desc_we = 1'b1; dma_desc_idx = idx; dma_desc_data = {nxt, flags, len, a};
            @(posedge clk); #1; dma_desc_we = 1'b0;
            dlock = 1'b0;
        end
    endtask
    task automatic dma_go(input ch, input [7:0] idx);
        begin
            while (dlock) @(posedge clk);
            dlock = 1'b1;
            @(posedge clk); #1; dma_start_valid = 1'b1; dma_start_ch = ch; dma_start_idx = idx;
            @(posedge clk); #1; dma_start_valid = 1'b0;
            dlock = 1'b0;
        end
    endtask

    // ------------------------------------------------------------------ read stream consumer (client 2 data, channel 0)
    localparam integer LQ = 8192;
    reg          ldl_q [0:LQ-1];
    integer      ldl_wp = 0, ldl_rp = 0;
    reg  [31:0]  r_ld = 32'h2468_ACE1;
    integer      ld_pct = 100;                         // % cycles the stream is ready
    integer      ld_got = 0, ld_exp = 0;
    integer      ld_t_start = 0, ld_t_first = 0, ld_first_seen = 0;
    reg          ld_en = 1'b1;
    always @(posedge clk) begin
        r_ld = xs(r_ld);
        dma_ld_ready <= ld_en && ((ld_pct >= 100) ? 1'b1 : ((r_ld[15:8] % 100) < ld_pct));
        if (rst_n && dma_ld_valid === 1'b1 && dma_ld_ready === 1'b1) begin
            env.dlv_rd(2, dma_ld_data);
            if (ldl_rp == ldl_wp) tb_p10_ddr.ck(`C_D_ORDER, 1'b0);
            else begin
                tb_p10_ddr.ckx(`C_D_LAST, (dma_ld_last === ldl_q[ldl_rp % LQ]), {ldl_rp[15:0], 15'd0, dma_ld_last});
                ldl_rp = ldl_rp + 1;
            end
            ld_got = ld_got + 1;
            if (!ld_first_seen) begin ld_first_seen = 1; ld_t_first = cyc; end
        end
    end

    // ------------------------------------------------------------------ write stream producer (client 3 data, channel 1)
    reg  [25:0]  dwa_q [0:LQ-1];
    integer      dwa_wp = 0, dwa_rp = 0;
    reg  [31:0]  r_st = 32'h0F1E_2D3C, r_wd = 32'h7777_1357;
    integer      st_pct = 100;
    integer      st_todo = 0, st_got = 0, st_exp = 0;
    integer      st_t_start = 0, st_t_first = 0, st_first_seen = 0;
    integer      st_gap = 0, st_gap_max = 0, st_prev_acc = -1;      // client-3 inter-accept gap while the stream is valid
    reg          st_en = 1'b1;
    reg  [255:0] st_nd;
    reg          st_busy;
    always @(posedge clk) begin
        if (!rst_n) begin
            dma_st_valid <= 1'b0;
        end else begin
            if (dma_st_valid === 1'b1 && dma_st_ready === 1'b1) begin
                if (dwa_rp == dwa_wp) tb_p10_ddr.ck(`C_D_ORDER, 1'b0);
                else begin env.exp_wr_beat(3, dwa_q[dwa_rp % LQ], dma_st_data, 32'd0); dwa_rp = dwa_rp + 1; end
                st_got = st_got + 1;
                if (!st_first_seen) begin st_first_seen = 1; st_t_first = cyc; end
                if (st_prev_acc >= 0) begin hist_add(7, cyc - st_prev_acc); if (cyc - st_prev_acc > st_gap_max) st_gap_max = cyc - st_prev_acc; end
                st_prev_acc = cyc;
                if (st_cam) begin cf_rp = cf_rp + 1; if (cam_wait > cam_wait_max) cam_wait_max = cam_wait; cam_wait = 0; end
            end else if (st_cam && dma_st_valid === 1'b1) cam_wait = cam_wait + 1;
            st_busy = (dma_st_valid === 1'b1) && (dma_st_ready !== 1'b1);
            if (!st_busy) begin
                r_st = xs(r_st);
                if (st_cam) begin
                    if (st_en && st_todo > 0 && (cf_wp - cf_rp) > 0) begin dma_st_valid <= 1'b1; dma_st_data <= cf_d[cf_rp % CFD]; st_todo = st_todo - 1; end
                    else dma_st_valid <= 1'b0;
                end else if (st_en && st_todo > 0 && ((st_pct >= 100) || ((r_st[15:8] % 100) < st_pct))) begin
                    nxt256(r_wd, st_nd);
                    dma_st_valid <= 1'b1; dma_st_data <= st_nd; st_todo = st_todo - 1;
                end else dma_st_valid <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------ status / irq observation
    reg  seen_done2 = 1'b0, seen_done3 = 1'b0, seen_err2 = 1'b0, seen_err3 = 1'b0;
    integer n_irq_done = 0, n_irq_err = 0;
    always @(posedge clk) begin
        if (dma_ch2_done === 1'b1) seen_done2 <= 1'b1;
        if (dma_ch3_done === 1'b1) seen_done3 <= 1'b1;
        if (dma_ch2_error === 1'b1) seen_err2 <= 1'b1;
        if (dma_ch3_error === 1'b1) seen_err3 <= 1'b1;
        if (dma_irq_done === 1'b1) n_irq_done <= n_irq_done + 1;
        if (dma_irq_error === 1'b1) n_irq_err <= n_irq_err + 1;
    end
    task automatic clear_seen(input ch);
        begin
            if (ch) begin seen_done3 = 1'b0; seen_err3 = 1'b0; end
            else begin seen_done2 = 1'b0; seen_err2 = 1'b0; end
        end
    endtask

    // ------------------------------------------------------------------ chain registration (expectations for every beat the chain must produce)
    task automatic chain_register(input ch, input [7:0] idx, output integer beats, irq_count); // ch 0: read, ch 1: write
        reg [7:0] i; reg [31:0] a; integer l, k, stop, hops;
        begin
            i = idx; beats = 0; hops = 0; stop = 0; irq_count = 0;
            while (!stop && hops < 256) begin
                a = dt_a[i]; l = dt_l[i];
                if (a[4:0] != 5'd0 || l == 0) stop = 1;
                else begin
                    for (k = 0; k < l; k = k + 1) begin
                        if (ch == 1'b0) begin
                            env.exp_rd_beat(2, a[30:5] + k);
                            ldl_q[ldl_wp % LQ] = (k == l - 1); ldl_wp = ldl_wp + 1;
                        end else begin
                            dwa_q[dwa_wp % LQ] = a[30:5] + k; dwa_wp = dwa_wp + 1;
                        end
                        beats = beats + 1;
                    end
                    if (dt_f[i][2]) irq_count = irq_count + 1;
                    if (dt_n[i] == 8'hFF) stop = 1; else begin i = dt_n[i]; hops = hops + 1; end
                end
            end
        end
    endtask
    // start a registered chain and wait for it (returns when all beats moved and the channel went idle, or on timeout)
    //   exp_err: the chain ends in an invalid descriptor (channel error + irq_error, nothing issued for it)
    integer dma_to2 = 0, dma_to3 = 0;
    integer irq_acc_exp = 0;                           // irq pulses expected from all completed chains (aggregate check while both channels run)
    reg     dma_irq_check = 1'b1;                      // off while both channels run concurrently (the irq counter is shared)
    task automatic dma_run_rd(input [7:0] idx, input integer tmo, input exp_err);
        integer w, ch_irq, irq0, irqe0;
        begin
            chain_register(1'b0, idx, ld_exp, ch_irq);
            ld_got = 0; ld_first_seen = 0;
            ld_t_start = cyc; irq0 = n_irq_done; irqe0 = n_irq_err;
            if (tb_p10_ddr.verbose > 2) $display("DBG %0d run_rd start idx=%0d beats=%0d", cyc, idx, ld_exp);
            dma_go(1'b0, idx);
            repeat (4) @(posedge clk);
            clear_seen(1'b0);
            w = 0;
            while (ld_got < ld_exp && w < tmo && !abort_all) begin @(posedge clk); w = w + 1; end
            if (abort_all) begin end
            else if (ld_got < ld_exp) begin tb_p10_ddr.ckx(`C_T_DMA_RD, 1'b0, {ld_got[15:0], ld_exp[15:0]}); dma_to2 = dma_to2 + 1; end
            else begin
                w = 0; while (dma_ch2_busy === 1'b1 && w < 512 && !abort_all) begin @(posedge clk); w = w + 1; end
                repeat (3) @(posedge clk);
                if (abort_all) begin end
                else if (exp_err) begin
                    tb_p10_ddr.ckx(`C_D_ERROR, (dma_ch2_busy !== 1'b1) && (dma_ch2_error === 1'b1) && (n_irq_err - irqe0) == 1, {w[15:0], n_irq_err[15:0] - irqe0[15:0]});
                end else begin
                    tb_p10_ddr.ckx(`C_D_DONE, (dma_ch2_busy !== 1'b1) && seen_done2 && !seen_err2, {w[15:0], 7'd0, seen_done2, 7'd0, seen_err2});
                    irq_acc_exp = irq_acc_exp + ch_irq;
                    if (dma_irq_check) tb_p10_ddr.ckx(`C_D_IRQ, (n_irq_done - irq0) == ch_irq && (n_irq_err - irqe0) == 0, {ch_irq[15:0], n_irq_done[15:0] - irq0[15:0], n_irq_err[15:0] - irqe0[15:0]});
                    hist_add(2, ld_t_first - ld_t_start); hist_add(3, cyc - ld_t_start);
                end
            end
        end
    endtask
    task automatic dma_run_wr(input [7:0] idx, input integer tmo, input exp_err);
        integer w, ch_irq, irq0, irqe0;
        begin
            chain_register(1'b1, idx, st_exp, ch_irq);
            st_got = 0; st_first_seen = 0; st_prev_acc = -1;
            st_t_start = cyc; irq0 = n_irq_done; irqe0 = n_irq_err;
            if (tb_p10_ddr.verbose > 2) $display("DBG %0d run_wr start idx=%0d beats=%0d", cyc, idx, st_exp);
            dma_go(1'b1, idx);
            st_todo = st_exp;
            repeat (4) @(posedge clk);
            clear_seen(1'b1);
            w = 0;
            while (st_got < st_exp && w < tmo && !abort_all) begin @(posedge clk); w = w + 1; end
            if (abort_all) begin st_todo = 0; end
            else if (st_got < st_exp) begin tb_p10_ddr.ckx(`C_T_DMA_WR, 1'b0, {st_got[15:0], st_exp[15:0]}); dma_to3 = dma_to3 + 1; st_todo = 0; end
            else begin
                w = 0; while ((dma_ch3_busy === 1'b1 || (!seen_done3 && !seen_err3)) && w < 4096 && !abort_all) begin @(posedge clk); w = w + 1; end
                repeat (3) @(posedge clk);
                if (abort_all) begin end
                else if (exp_err) begin
                    tb_p10_ddr.ckx(`C_D_ERROR, (dma_ch3_busy !== 1'b1) && (dma_ch3_error === 1'b1) && (n_irq_err - irqe0) == 1, {w[15:0], n_irq_err[15:0] - irqe0[15:0]});
                end else begin
                    tb_p10_ddr.ckx(`C_D_DONE, (dma_ch3_busy !== 1'b1) && seen_done3 && !seen_err3, {w[15:0], 7'd0, seen_done3, 7'd0, seen_err3});
                    if (!(seen_done3 && !seen_err3) && tb_p10_ddr.verbose > 2) $display("DBG write chain stuck: status=%h busy=%b cred=%h pend_w=%0d rq=%0d cyc=%0d st_got=%0d st_exp=%0d st_todo=%0d dwa=%0d/%0d valid=%b ready=%b q3=%0d/%0d", dma_status, client_busy, client_credit, env.pend_writes(0), env.pend_reads(0), cyc, st_got, st_exp, st_todo, dwa_rp, dwa_wp, dma_st_valid, dma_st_ready, env.qw_rp[3], env.qw_wp[3]);
                    irq_acc_exp = irq_acc_exp + ch_irq;
                    if (dma_irq_check) tb_p10_ddr.ckx(`C_D_IRQ, (n_irq_done - irq0) == ch_irq && (n_irq_err - irqe0) == 0, {ch_irq[15:0], n_irq_done[15:0] - irq0[15:0], n_irq_err[15:0] - irqe0[15:0]});
                    hist_add(4, st_t_first - st_t_start); hist_add(5, cyc - st_t_start);
                end
            end
        end
    endtask

    // ------------------------------------------------------------------ random chain builders
    reg [31:0] r_dm = 32'h5A5A_1234;
    integer    dm_desc_cnt = 0;
    // builds nd descriptors (base index ib) with beats in [lmin,lmax], addresses 32-byte aligned inside [lo, lo+2^wl); last gets irq
    task automatic build_chain(input [7:0] ib, input integer nd, input integer lmin, input integer lmax, input [31:0] lo, input integer wl,
                               input wr, input integer irq_last);
        integer d, len, span; reg [31:0] a; reg [7:0] fl, nx;
        begin
            for (d = 0; d < nd; d = d + 1) begin
                r_dm = xs(r_dm); len = lmin + (r_dm[23:8] % (lmax - lmin + 1));
                span = (1 << (wl - 5)) - len; if (span < 1) span = 1;
                r_dm = xs(r_dm); a = lo + ((r_dm % span) << 5);
                fl = {7'd0, wr} | ((d == nd - 1 && irq_last != 0) ? 8'h04 : 8'h00);
                nx = (d == nd - 1) ? 8'hFF : (ib + d + 1);
                if (tb_p10_ddr.verbose > 2) $display("DBG %0d build idx=%0d a=%h len=%0d fl=%h nx=%0d", cyc, ib + d, a, len, fl, nx);
                dma_prog(ib + d, a, len[15:0], fl, nx);
                dm_desc_cnt = dm_desc_cnt + 1;
            end
        end
    endtask


    // ============================================================================================================================
    // CPU window master (client 4): AHB-Lite 64-bit, single and pipelined transfers, protocol monitor
    // ============================================================================================================================
    function [31:0] ahb_be32(input [31:0] a, input [2:0] size);          // byte enables inside the 32 B beat
        begin
            case (size)
                3'd2:    ahb_be32 = 32'h0000_000F << (a[4:2] * 4);
                3'd3:    ahb_be32 = 32'h0000_00FF << (a[4:3] * 8);
                default: ahb_be32 = 32'd0;
            endcase
        end
    endfunction
    function ahb_legal(input [31:0] a, input [2:0] size);
        begin ahb_legal = (size == 3'd2 && a[1:0] == 2'b00) || (size == 3'd3 && a[2:0] == 3'b000); end
    endfunction
    function [255:0] ahb_beat_data(input [31:0] a, input [2:0] size, input [63:0] wd);
        reg [255:0] t;
        begin
            t = 256'd0;
            if (size == 3'd3) t[a[4:3] * 64 +: 64] = wd;
            else              t[a[4:2] * 32 +: 32] = a[2] ? wd[63:32] : wd[31:0];
            ahb_beat_data = t;
        end
    endfunction
    integer ahb_n = 0, ahb_err = 0, ahb_wait_max = 0, ahb_to = 0;
    // legal transfers: the read data is checked against the observer's expectation; illegal ones must answer ERROR and never reach the DDR
    task automatic ahb_check_done(input [31:0] a, input wr, input [2:0] size, input [63:0] rd, input rsp);
        reg legal; reg [255:0] eb, got; reg [31:0] eu, be; reg okq; reg [63:0] info;
        begin
          if (!abort_all) begin
            legal = ahb_legal(a, size);
            info = {a, 29'd0, size};
            tb_p10_ddr.ckx(`C_A_RESP, rsp === !legal, info);
            if (rsp !== !legal && tb_p10_ddr.verbose > 0) $display("DBG A_RESP mismatch cyc=%0d a=%h wr=%b size=%0d rsp=%b busy=%b cred=%h pend_r=%0d pend_w=%0d mi: cmd_en=%b cmd=%b addr=%h wen=%b rdy_c=%b rdy_d=%b mode=%0d", cyc, a, wr, size, rsp, client_busy, client_credit, env.pend_reads(0), env.pend_writes(0), mi_cmd_en, mi_cmd, mi_addr, mi_wr_data_en, mi_cmd_ready, mi_wr_data_rdy, env.u_model.mode);
            if (legal && !wr) begin
                env.qd_get(4, eb, eu, okq);
                tb_p10_ddr.ckx(`C_CL_RD_EARLY, okq, 64'd4);
                if (okq) begin
                    be = ahb_be32(a, size); got = 256'd0;
                    if (size == 3'd3) got[a[4:3] * 64 +: 64] = rd; else got[a[4:2] * 32 +: 32] = rd[a[2] * 32 +: 32];
                    tb_p10_ddr.ckx(`C_A_DATA, env.bytes_eq(got, eb, eu | ~be), info);
                    if (size == 3'd2) tb_p10_ddr.ckx(`C_A_LANE, rd[(a[2] ? 0 : 32) +: 32] === 32'd0, info);
                end
            end
            ahb_n = ahb_n + 1; if (rsp) ahb_err = ahb_err + 1;
          end
        end
    endtask
    task automatic ahb_xfer(input [31:0] a, input wr, input [2:0] size, input [63:0] wd, output [63:0] rd, output rsp, input integer tmo_h);
        integer n, t0; reg legal;
        begin
            legal = ahb_legal(a, size);
            t0 = cyc;
            @(posedge hclk); #1;
            hsel = 1'b1; htrans = 2'b10; haddr = a; hwrite = wr; hsize = size; hburst = 3'b000; hprot = 4'b0000;
            if (legal) begin
                if (wr) env.exp_wr(4, a, ahb_beat_data(a, size, wd), ~ahb_be32(a, size));
                else    env.exp_rd(4, a);
            end
            @(posedge hclk); #1;
            hsel = 1'b0; htrans = 2'b00; hwrite = 1'b0; hwdata = wd;
            n = 0;
            @(posedge hclk);
            while (hready !== 1'b1 && n < tmo_h) begin @(posedge hclk); n = n + 1; end
            rd = hrdata; rsp = (hresp === 1'b1);
            if (n >= tmo_h) begin tb_p10_ddr.ckx(`C_T_AHB, 1'b0, {a, 32'd0}); ahb_to = ahb_to + 1; end
            else begin
                if (n > ahb_wait_max) ahb_wait_max = n;
                ahb_check_done(a, wr, size, rd, rsp);
                hist_add(6, cyc - t0);
            end
            #1 hwdata = 64'd0;
        end
    endtask
    task automatic ahb_idle(input integer n);
        integer k;
        begin for (k = 0; k < n; k = k + 1) @(posedge hclk); end
    endtask
    // pipelined sequence (all legal): addresses driven back to back, next address phase overlapping the data phase
    reg [31:0] pa [0:63];
    reg        pw [0:63];
    reg [2:0]  ps [0:63];
    reg [63:0] pd [0:63];
    task automatic ahb_pipe(input integer n, input integer tmo_h);
        integer ad, dph, w, done_n;
        begin
            ad = 0; dph = -1; w = 0; done_n = 0;
            @(posedge hclk); #1;
            hsel = 1'b1; htrans = 2'b10; haddr = pa[0]; hwrite = pw[0]; hsize = ps[0];
            if (pw[0]) env.exp_wr(4, pa[0], ahb_beat_data(pa[0], ps[0], pd[0]), ~ahb_be32(pa[0], ps[0])); else env.exp_rd(4, pa[0]);
            while (done_n < n && w < tmo_h) begin
                @(posedge hclk); w = w + 1;
                if (hready === 1'b1) begin
                    if (dph >= 0) begin ahb_check_done(pa[dph], pw[dph], ps[dph], hrdata, (hresp === 1'b1)); done_n = done_n + 1; end
                    dph = (ad < n) ? ad : -1;
                    ad = ad + 1;
                    #1;
                    if (ad < n) begin
                        htrans = 2'b10; haddr = pa[ad]; hwrite = pw[ad]; hsize = ps[ad];
                        if (pw[ad]) env.exp_wr(4, pa[ad], ahb_beat_data(pa[ad], ps[ad], pd[ad]), ~ahb_be32(pa[ad], ps[ad])); else env.exp_rd(4, pa[ad]);
                    end else begin hsel = 1'b0; htrans = 2'b00; hwrite = 1'b0; end
                    if (dph >= 0) hwdata = pd[dph];
                end
            end
            if (done_n < n) tb_p10_ddr.ckx(`C_T_AHB, 1'b0, {32'hFFFF_0000, done_n[15:0], n[15:0]});
            @(posedge hclk); #1; hwdata = 64'd0;
        end
    endtask

    // ------------------------------------------------------------------ AHB-Lite protocol monitor
    reg h_err1 = 1'b0;
    always @(posedge hclk) begin
        if (hresetn === 1'b1 && obs_en) begin
            if ((^{hready, hresp}) === 1'bx) tb_p10_ddr.ckf(`C_A_ERR_PROTO, 1);
            else begin
                if (hresp && hready && !h_err1) tb_p10_ddr.ckf(`C_A_ERR_PROTO, 2);          // an ERROR response must start with HREADY low
                if (h_err1 && !(hresp && hready))  tb_p10_ddr.ckf(`C_A_ERR_PROTO, 3);          // ... and last exactly two cycles
            end
            h_err1 <= (hresp === 1'b1) && (hready === 1'b0);
        end else h_err1 <= 1'b0;
    end


    // ============================================================================================================================
    // background masters ("daemons") used by the load, reset and soak scenarios
    // ============================================================================================================================
    reg         dd_dr = 1'b0, dd_dw = 1'b0, dd_ah = 1'b0;                     // enables: DMA read / DMA write / CPU
    reg  [31:0] dr_lo = 32'h1020_0000, dw_lo = 32'h1000_0000, ah_lo = 32'h1044_0000, ah_rlo = 32'h1044_0000;   // CPU: writes inside ah_lo window, reads inside ah_rlo window
    integer     dr_wl = 17, dw_wl = 17, ah_wl = 17, ah_rwl = 17;                           // window = 2^wl bytes (<= 128 KiB: one translated area)
    integer     dr_lmin = 1, dr_lmax = 16, dr_nd = 12, dw_lmin = 1, dw_lmax = 16, dw_nd = 12, dr_gap = 0, dw_gap = 0;
    integer     ah_wr_pct = 40, ah_gap = 0, ah_bad_pct = 0, ah_pipe_pct = 0;  // CPU: % writes, idle hclk cycles between transfers, % illegal, % pipelined bursts
    integer     dr_chains = 0, dw_chains = 0, ah_xfers = 0;
    reg         dr_busy = 1'b0, dw_busy = 1'b0, ah_busy = 1'b0;
    reg         dma_cc = 1'b0;                                                // 1: chains on both channels at once (RTL finding F1: a chained next-descriptor fetch can collide with the other channel's start)
    integer     nde;
    reg  [31:0] r_ah = 32'hC001_D00D;
    initial begin : dd_read
        forever begin
            if (!dd_dr || abort_all || !rst_n) begin dr_busy = 1'b0; @(posedge clk); end
            else begin
                dr_busy = 1'b1;
                nde = (dd_dw && !dma_cc) ? 1 : dr_nd;
                build_chain(8'd0, nde, dr_lmin, dr_lmax, dr_lo, dr_wl, 1'b0, 1);
                if (!abort_all) dma_run_rd(8'd0, 300000, 1'b0);
                dr_chains = dr_chains + 1;
                if (dr_gap > 0) repeat (dr_gap) @(posedge clk);
            end
        end
    end
    initial begin : dd_write
        forever begin
            if (!dd_dw || abort_all || !rst_n) begin dw_busy = 1'b0; @(posedge clk); end
            else begin
                dw_busy = 1'b1;
                nde = (dd_dr && !dma_cc) ? 1 : dw_nd;
                build_chain(8'd128, nde, dw_lmin, dw_lmax, dw_lo, dw_wl, 1'b1, 1);
                if (!abort_all) dma_run_wr(8'd128, 300000, 1'b0);
                dw_chains = dw_chains + 1;
                if (dw_gap > 0) repeat (dw_gap) @(posedge clk);
            end
        end
    end
    initial begin : dd_cpu
        reg [63:0] rd; reg rs; reg [31:0] a; integer sz, k, nb; reg wr; reg [31:0] dh, dl;
        forever begin
            if (!dd_ah || abort_all || !hresetn) begin ah_busy = 1'b0; @(posedge hclk); end
            else begin
                ah_busy = 1'b1;
                r_ah = xs(r_ah);
                if ((r_ah[15:8] % 100) < ah_pipe_pct) begin                        // pipelined burst of 4..12 legal transfers
                    nb = 4 + (r_ah[23:16] % 9);
                    for (k = 0; k < nb; k = k + 1) begin
                        r_ah = xs(r_ah); sz = r_ah[0] ? 3 : 2;
                        r_ah = xs(r_ah); a = r_ah[25:3] << 3; if (sz == 2 && r_ah[2]) a = a + 4;
                        r_ah = xs(r_ah); wr = ((r_ah[15:8] % 100) < ah_wr_pct);
                        a = wr ? (ah_lo + (a & ((32'd1 << ah_wl) - 1))) : (ah_rlo + (a & ((32'd1 << ah_rwl) - 1)));
                        pa[k] = a; pw[k] = wr; ps[k] = sz[2:0];
                        r_ah = xs(r_ah); dh = r_ah; r_ah = xs(r_ah); dl = r_ah; pd[k] = {dh, dl};
                    end
                    if (!abort_all) ahb_pipe(nb, 4000);
                    ah_xfers = ah_xfers + nb;
                end else begin
                    r_ah = xs(r_ah);
                    if ((r_ah[15:8] % 100) < ah_bad_pct) begin                        // illegal transfer: ERROR, no DDR access
                        r_ah = xs(r_ah); a = ah_lo + ((r_ah[25:0]) & ((32'd1 << ah_wl) - 1));
                        r_ah = xs(r_ah);
                        case (r_ah[10:8] % 4)
                            0: begin sz = 0; end
                            1: begin sz = 1; a = {a[31:1], 1'b0}; end
                            2: begin sz = 3; a = {a[31:3], 3'd4}; end
                            default: begin sz = 2; a = {a[31:2], 2'd2}; end
                        endcase
                        r_ah = xs(r_ah); wr = r_ah[7];
                        dh = r_ah; dl = xs(r_ah);
                        if (!abort_all) ahb_xfer(a, wr, sz[2:0], {dh, dl}, rd, rs, 4000);
                    end else begin
                        r_ah = xs(r_ah); sz = r_ah[0] ? 3 : 2;
                        r_ah = xs(r_ah); a = r_ah[25:3] << 3; if (sz == 2 && r_ah[2]) a = a + 4;
                        r_ah = xs(r_ah); wr = ((r_ah[15:8] % 100) < ah_wr_pct);
                        a = wr ? (ah_lo + (a & ((32'd1 << ah_wl) - 1))) : (ah_rlo + (a & ((32'd1 << ah_rwl) - 1)));
                        r_ah = xs(r_ah); dh = r_ah; r_ah = xs(r_ah); dl = r_ah;
                        if (!abort_all) ahb_xfer(a, wr, sz[2:0], {dh, dl}, rd, rs, 4000);
                    end
                    ah_xfers = ah_xfers + 1;
                end
                if (ah_gap > 0) repeat (ah_gap) @(posedge hclk);
            end
        end
    end
    // stop everything and let it drain (no reset): daemons finish their current chain / transfer
    task automatic daemons_off;
        integer w;
        begin
            dd_dr = 1'b0; dd_dw = 1'b0; dd_ah = 1'b0; sv_left = 0; sv_run = 1'b0;
            w = 0; while ((dr_busy || dw_busy || ah_busy || !sv_idle(0)) && w < 400000) begin @(posedge clk); w = w + 1; end
            if (w >= 400000) tb_p10_ddr.ckx(`C_T_QUIET, 1'b0, {dr_busy, dw_busy, ah_busy, sv_idle(0)});
        end
    endtask
    task automatic vs_on(input integer wr_pct, input integer skew, input integer mask_sel, input integer cgap, input integer dgap, input integer wlo, input integer wn);
        begin
            sv_wr_pct = wr_pct; sv_skew = skew; sv_mask_sel = mask_sel; sv_cgap = cgap; sv_dgap = dgap; sv_wlo = wlo; sv_wn = wn;
            sv_left = -1; sv_run = 1'b1;
        end
    endtask


    // ============================================================================================================================
    // measurement collectors: min / mean / p99 / max histograms (UI cycles)
    //   0 VFB read accept->data   2 DMA rd start->first beat   3 DMA rd start->last beat   4 DMA wr start->first beat accepted
    //   5 DMA wr start->done      6 CPU transfer               7 client-3 inter-accept gap  8 DMA rd beat-to-beat gap
    // ============================================================================================================================
    localparam integer HN = 10;
    integer h_cnt [0:HN-1];
    integer h_sum [0:HN-1];
    integer h_max [0:HN-1];
    integer h_min [0:HN-1];
    integer h_bin [0:HN*1024-1];
    integer hk, hb;
    initial begin
        for (hk = 0; hk < HN; hk = hk + 1) begin h_cnt[hk] = 0; h_sum[hk] = 0; h_max[hk] = 0; h_min[hk] = 1 << 30; end
        for (hb = 0; hb < HN * 1024; hb = hb + 1) h_bin[hb] = 0;
    end
    task automatic hist_add(input integer k, input integer v);
        integer b;
        begin
            b = (v < 0) ? 0 : ((v > 1023) ? 1023 : v);
            h_bin[k * 1024 + b] = h_bin[k * 1024 + b] + 1;
            h_cnt[k] = h_cnt[k] + 1; h_sum[k] = h_sum[k] + v;
            if (v > h_max[k]) h_max[k] = v;
            if (v < h_min[k]) h_min[k] = v;
        end
    endtask
    task automatic hist_clear(input integer k);
        integer b;
        begin
            h_cnt[k] = 0; h_sum[k] = 0; h_max[k] = 0; h_min[k] = 1 << 30;
            for (b = 0; b < 1024; b = b + 1) h_bin[k * 1024 + b] = 0;
        end
    endtask
    function integer hist_p99(input integer k);
        integer b, acc, tgt, r;
        begin
            tgt = (h_cnt[k] * 99 + 99) / 100; acc = 0; r = 0;
            for (b = 0; b < 1024; b = b + 1) begin
                acc = acc + h_bin[k * 1024 + b];
                if (acc >= tgt && r == 0 && h_cnt[k] > 0) r = b + 1;
            end
            hist_p99 = (r == 0) ? 0 : r - 1;
        end
    endfunction
    task automatic hist_report(input [8*40-1:0] tag, input integer k);
        begin
            if (h_cnt[k] > 0)
                $display("MEAS %0s n=%0d min=%0d mean=%0d.%02d p99=%0d max=%0d", tag, h_cnt[k], h_min[k], h_sum[k] / h_cnt[k],
                         ((h_sum[k] % h_cnt[k]) * 100) / h_cnt[k], hist_p99(k), h_max[k]);
            else $display("MEAS %0s n=0", tag);
        end
    endtask

    // ============================================================================================================================
    // always-on invariants of the DUT status outputs
    // ============================================================================================================================
    reg          inv_en = 1'b1;
    reg  [4:0]   err_allow = 5'd0;                      // err bits a scenario provokes on purpose
    integer      inv_n = 0;
    always @(posedge clk) begin
        if (rst_n === 1'b1 && obs_en && inv_en) begin
            inv_n = inv_n + 1;
            if ((^{vfb_cmd_ready, vfb_wr_data_rdy, vfb_rd_data_valid_dut, vfb_rd_data_end_dut, dma_ld_valid_dut, dma_st_ready,
                   dma_ch2_busy, dma_ch2_done, dma_ch2_error, dma_ch3_busy, dma_ch3_done, dma_ch3_error, dma_irq_done, dma_irq_error,
                   client_busy, err}) === 1'bx) tb_p10_ddr.ckf(`C_CL_X, 0);
            if ((^client_credit) !== 1'bx) begin
                if (client_credit[7:0] > 8'd64 || client_credit[15:8] > 8'd2 || client_credit[23:16] > 8'd32 ||
                    client_credit[31:24] > 8'd2 || client_credit[39:32] > 8'd2) tb_p10_ddr.ckf(`C_CL_CREDIT, client_credit);
            end
            if (((err & ~err_allow) !== 5'd0) && (^err) !== 1'bx) tb_p10_ddr.ckf(`C_CL_ERR, err);
            if ((^dma_status) !== 1'bx) begin
                if (dma_status[5:0] !== {dma_ch3_error, dma_ch3_done, dma_ch3_busy, dma_ch2_error, dma_ch2_done, dma_ch2_busy} ||
                    dma_status[9] !== 1'b0 || dma_status[13] !== 1'b0 || dma_status[31:22] !== 10'd0 ||
                    dma_status[17:14] > 4'd8 || dma_status[21:18] > 4'd8) tb_p10_ddr.ckf(`C_D_STATUS, dma_status);
            end
        end
    end
    task automatic inv_flush;
        begin
            tb_p10_ddr.bulk(`C_CL_X, inv_n); tb_p10_ddr.bulk(`C_CL_CREDIT, inv_n); tb_p10_ddr.bulk(`C_CL_ERR, inv_n); tb_p10_ddr.bulk(`C_D_STATUS, inv_n);
            inv_n = 0;
        end
    endtask

    // ============================================================================================================================
    // reset / start-up
    // ============================================================================================================================
    task automatic reset_masters;
        begin
            sv_run = 1'b0; sv_left = 0; sc_rp = sc_wp; sd_rp = sd_wp; sv_nwc = 0; sv_nwd = 0;
            sv_cen = 1'b0; sv_wen = 1'b0;
            vmon_flush;
            ldl_rp = ldl_wp; dwa_rp = dwa_wp; ld_exp = 0; ld_got = 0; st_exp = 0; st_got = 0; st_todo = 0;
            dma_desc_we = 1'b0; dma_start_valid = 1'b0; dlock = 1'b0;
            hsel = 1'b0; htrans = 2'b00; hwrite = 1'b0; hwdata = 64'd0;
        end
    endtask
    // pulse the resets: DUT first, model (calibration) later, as the V2 shell does; everything is reset together
    task automatic do_reset(input integer dut_cycles, input integer model_extra);
        begin
            obs_en = 1'b0; abort_all = 1'b1;
            @(posedge clk); #1; rst_n = 1'b0; hresetn = 1'b0; arst_n = 1'b0; vm_rst_n = 1'b0;
            repeat (dut_cycles) @(posedge clk);
            #1 rst_n = 1'b1; hresetn = 1'b1;
            repeat (model_extra) @(posedge clk);
            #1 arst_n = 1'b1;
            repeat (10) @(posedge clk);
            reset_masters;
            env.flush_all;
            abort_all = 1'b0;
            repeat (4) @(posedge clk);
            obs_en = 1'b1;
        end
    endtask


    // ============================================================================================================================
    // G1 helpers and scenarios
    // ============================================================================================================================
    task automatic model_cfg(input integer mode, input integer pc, input integer pd, input integer lmin, input integer lmax, input integer refon);
        begin
            env.u_model.mode = mode; env.u_model.p_cmd = pc; env.u_model.p_data = pd;
            env.u_model.lat_min = lmin; env.u_model.lat_max = lmax; env.u_model.ref_on = (refon != 0);
        end
    endtask
    task automatic model_default;
        begin model_cfg(0, 200, 200, 9, 21, 1); env.u_model.stall_all = 1'b0; end
    endtask

    // byte-address helpers for the areas (all inside a 128 KiB window that the env translates into the model)
    function [31:0] area_base(input integer a);
        begin
            case (a)
                0: area_base = 32'h1000_0000;     // tensor heap
                1: area_base = 32'h1020_0000;     // weight stage
                2: area_base = 32'h1028_0000;     // record bundle
                3: area_base = 32'h1030_0000;     // output ring
                4: area_base = 32'h1040_0000;     // LIF shadow
                5: area_base = 32'h1044_0000;     // CPU workspace
                6: area_base = 32'h2000_0000;     // camera raw ring
                default: area_base = 32'h3000_0000; // event spool
            endcase
        end
    endfunction
    // DMA write chain of one descriptor then read it back (data checked by the observer against the shadow)
    task automatic dma_wr_rd(input [31:0] a, input integer len);
        begin
            dma_prog(8'd128, a, len[15:0], 8'h05, 8'hFF);
            dma_run_wr(8'd128, 20000 + len * 40, 1'b0);
            dma_prog(8'd0, a, len[15:0], 8'h04, 8'hFF);
            dma_run_rd(8'd0, 20000 + len * 40, 1'b0);
        end
    endtask
    task automatic ahb_wr(input [31:0] a, input [2:0] size, input [63:0] d);
        reg [63:0] r; reg rs;
        begin ahb_xfer(a, 1'b1, size, d, r, rs, 3000); end
    endtask
    task automatic ahb_rd(input [31:0] a, input [2:0] size);
        reg [63:0] r; reg rs;
        begin ahb_xfer(a, 1'b0, size, 64'd0, r, rs, 3000); end
    endtask

    // ------------------------------------------------------------------ G1.a synthetic VFB port traffic in every model mode and skew class
    task automatic g1_vfb_modes(input integer nops);
        integer m, k, sk, w;
        begin
            for (m = 0; m <= 4; m = m + 1) begin
                for (k = 0; k < 4; k = k + 1) begin
                    sk = (k == 0) ? 0 : (k == 1) ? 1 : (k == 2) ? 2 : 4;
                    model_cfg(m, 200, 200, 9, 21, 1);
                    case (k)
                        0: vfb_random(nops, 50, sk, 0, 0, 0, 0, 128);
                        1: vfb_random(nops, 60, sk, 1, 20, 20, 32'h10000, 128);
                        2: vfb_random(nops, 40, sk, 5, 0, 40, 32'h20000, 256);
                        default: vfb_random(nops, 70, sk, 5, 40, 0, 32'h2FF80, 128);
                    endcase
                    finish_check(100 + m * 10 + k, 0);
                end
            end
            model_default;
        end
    endtask
    // ------------------------------------------------------------------ G1.b model readiness / latency corners (random mode)
    task automatic g1_model_corners(input integer nops);
        integer k, pc, pd, l0, l1;
        begin
            for (k = 0; k < 6; k = k + 1) begin
                case (k)
                    0: begin pc = 256; pd = 256; l0 = 1;  l1 = 1;  end
                    1: begin pc = 64;  pd = 64;  l0 = 9;  l1 = 21; end
                    2: begin pc = 256; pd = 24;  l0 = 9;  l1 = 21; end
                    3: begin pc = 24;  pd = 256; l0 = 9;  l1 = 21; end
                    4: begin pc = 200; pd = 200; l0 = 40; l1 = 60; end
                    default: begin pc = 256; pd = 256; l0 = 3; l1 = 3; end
                endcase
                model_cfg(0, pc, pd, l0, l1, (k != 0));
                vfb_random(nops, 50, 1, 5, 0, 0, 0, 64);
                finish_check(200 + k, 0);
            end
            model_default;
        end
    endtask
    // ------------------------------------------------------------------ G1.c DMA channels: every length class against all areas
    task automatic g1_dma_lengths(input integer rounds);
        integer r, j, len, ar;
        begin
            for (r = 0; r < rounds; r = r + 1) begin
                for (j = 0; j < 12; j = j + 1) begin
                    case (j)
                        0: len = 1;   1: len = 2;   2: len = 3;   3: len = 7;   4: len = 8;   5: len = 9;
                        6: len = 15;  7: len = 16;  8: len = 17;  9: len = 31;  10: len = 64; default: len = 255;
                    endcase
                    ar = (r * 12 + j) % 8;
                    dma_wr_rd(area_base(ar) + (((r * 7 + j * 3) % 200) << 5), len);
                end
                finish_check(300 + r, 0);
            end
        end
    endtask
    // ------------------------------------------------------------------ G1.d CPU window: 32/64 bit, all lanes, read-back
    task automatic g1_ahb_lanes;
        integer ar, ln, k; reg [31:0] a, d_hi, d_lo; reg [63:0] d;
        begin
            for (ar = 0; ar < 8; ar = ar + 1) begin
                for (ln = 0; ln < 4; ln = ln + 1) begin
                    a = area_base(ar) + 32'h40 + (ln << 3);
                    d_hi = 32'hA5A5_0000 + ar * 256 + ln; d_lo = 32'h1234_0000 + ar * 256 + ln * 16; d = {d_hi, d_lo};
                    ahb_wr(a, 3'd3, d);                 // 64 bit
                    ahb_rd(a, 3'd3);
                    ahb_wr(a + 32'd4, 3'd2, {d[31:0], d[63:32]});     // 32 bit at haddr[2] = 1 : data on hwdata[63:32]
                    ahb_rd(a + 32'd4, 3'd2);
                    ahb_rd(a, 3'd2);                    // 32 bit read of the low word
                    ahb_wr(a, 3'd2, {32'd0, 32'hDEAD_0000 + ln});     // 32 bit write, haddr[2] = 0
                    ahb_rd(a, 3'd3);
                end
            end
            finish_check(400, 0);
        end
    endtask
    // illegal sizes / alignments: AHB ERROR, never a DDR access
    task automatic g1_ahb_errors;
        integer k;
        begin
            for (k = 0; k < 8; k = k + 1) begin
                ahb_rd(area_base(k) + 32'h100, 3'd0);                // byte
                ahb_wr(area_base(k) + 32'h101, 3'd0, 64'h55);
                ahb_rd(area_base(k) + 32'h102, 3'd1);                // halfword
                ahb_wr(area_base(k) + 32'h106, 3'd1, 64'h5555);
                ahb_rd(area_base(k) + 32'h104, 3'd3);                // misaligned dword
                ahb_wr(area_base(k) + 32'h10C, 3'd3, 64'h1234);
                ahb_rd(area_base(k) + 32'h102, 3'd2);                // misaligned word
                ahb_wr(area_base(k) + 32'h106, 3'd2, 64'h4321);
                ahb_rd(area_base(k) + 32'h100, 3'd4);                // 128 bit
                ahb_rd(area_base(k) + 32'h100, 3'd5);                // 256 bit
            end
            finish_check(401, 0);
        end
    endtask
    // pipelined (back to back) AHB sequences
    task automatic g1_ahb_pipe(input integer rounds);
        integer r, k, n; reg [31:0] base, d_hi, d_lo;
        begin
            for (r = 0; r < rounds; r = r + 1) begin
                base = area_base(r % 8) + 32'h800 + (r << 8);
                n = 12;
                for (k = 0; k < n; k = k + 1) begin
                    pa[k] = base + (k << 3) + ((k & 1) ? 32'd4 : 32'd0);
                    pw[k] = (k < 6);
                    ps[k] = (k & 1) ? 3'd2 : 3'd3;
                    d_hi = 32'hC0DE_0000 + r * 16 + k; d_lo = 32'h0BAD_0000 + k; pd[k] = {d_hi, d_lo};
                end
                // reads of exactly what the first half wrote (aligned lanes as written)
                for (k = 6; k < n; k = k + 1) begin pa[k] = pa[k - 6]; ps[k] = ps[k - 6]; pw[k] = 1'b0; end
                ahb_pipe(n, 3000);
            end
            finish_check(402, 0);
        end
    endtask
    // invalid VFB command codes are swallowed (no DDR command) and set err[4] as documented; sticky until reset
    task automatic g1_vfb_badcmd;
        integer k, w;
        begin
            err_allow = 5'b10000;
            for (k = 2; k < 8; k = k + 1) sv_push_cmd(k[2:0], 26'h0000_040 + k);
            w = 0; while (!sv_idle(0) && w < 2000) begin @(posedge clk); w = w + 1; end
            tb_p10_ddr.ckx(`C_VFB_BADCMD, w < 2000, w);
            repeat (20) @(posedge clk);
            tb_p10_ddr.ckx(`C_VFB_BADCMD, err === 5'b10000, {59'd0, err});
            tb_p10_ddr.ckx(`C_VFB_BADCMD, n_vbad_acc == 6, n_vbad_acc);
            finish_check(403, 0);
            err_allow = 5'd0;
            do_reset(6, 20);                                  // err is sticky until reset
            tb_p10_ddr.ckx(`C_VFB_BADCMD, err === 5'd0, {59'd0, err});
            n_vbad_acc = 0;
        end
    endtask


    // ============================================================================================================================
    // G2: the unmodified vfb_behav_model on the VFB port, video timing in a reduced geometry that keeps the 1280-pixel line, the
    // 1650-clock line period and the real display : camera rate ratio (display 3.456 M beats/s, camera 1.728 M beats/s = half rate):
    //   active 1280 x 24 lines (1 920 beats per frame), display frame 25 lines, camera frame 50 lines, three-slot ring
    // ============================================================================================================================
    localparam integer HT = 1650, HA = 1280, VAC = 24, VTD = 25, VTC = 50;
    localparam integer NPIX = HA * VAC;
    localparam integer IMGB = NPIX / 16;
    reg         vin_clk = 1'b0;
    always #6.734 vin_clk = ~vin_clk;                    // 74.25 MHz camera side pixel clock
    reg         vout_clk = 1'b0;
    always #6.742 vout_clk = ~vout_clk;                  // display pixel clock (asynchronous to the others)
    reg         vin_vs_n = 1'b1, vin_de = 1'b0;
    reg  [15:0] vin_data = 16'd0;
    reg         vout_vs_n = 1'b1, vout_de = 1'b0;
    wire        vm_full, vm_empty, vm_den;
    wire [15:0] vm_pix;

    EITS_VFB_RGB565_TRIPLE_720P #(.IMG_BEATS(IMGB), .SLOT_STRIDE(524288), .WF_BEATS(256), .RF_BEATS(256), .BURST(32)) u_vfb (
        .I_rst_n(vm_rst_n), .I_dma_clk(clk), .I_wr_halt(1'b0), .I_rd_halt(1'b0),
        .I_vin0_clk(vin_clk), .I_vin0_vs_n(vin_vs_n), .I_vin0_de(vin_de), .I_vin0_data(vin_data), .O_vin0_fifo_full(vm_full),
        .I_vout0_clk(vout_clk), .I_vout0_vs_n(vout_vs_n), .I_vout0_de(vout_de), .O_vout0_den(vm_den), .O_vout0_data(vm_pix),
        .O_vout0_fifo_empty(vm_empty),
        .I_cmd_ready(vfb_cmd_ready), .O_cmd(vm_cmd), .O_cmd_en(vm_cmd_en), .O_addr(vm_addr),
        .I_wr_data_rdy(vfb_wr_data_rdy), .O_wr_data_en(vm_wen), .O_wr_data_end(vm_wend), .O_wr_data(vm_wdata), .O_wr_data_mask(vm_wmask),
        .I_rd_data_valid(vfb_rd_data_valid), .I_rd_data_end(vfb_rd_data_end), .I_rd_data(vfb_rd_data), .I_init_calib_complete(arst_n));

    function [15:0] pat(input integer id, input integer x, input integer y);
        integer h;
        begin
            h = x * 37 + y * 911 + id * 7919 + ((x ^ (y << 3)) * 13);
            pat = {id[3:0], h[11:0]};
        end
    endfunction
    reg         cam_run = 1'b0, dsp_run = 1'b0;
    integer     vi_x = 0, vi_y = 0, cam_id = 1, cam_started = 0;
    always @(posedge vin_clk) begin
        if (!cam_run) begin vin_vs_n <= 1'b1; vin_de <= 1'b0; vi_x <= 0; vi_y <= 0; end
        else begin
            vin_vs_n <= !(vi_y == 0 && vi_x < 4);
            vin_de   <= (vi_y >= 1 && vi_y <= VAC && vi_x < HA);
            vin_data <= pat(cam_id, vi_x, vi_y - 1);
            if (vi_y == 0 && vi_x == 0) cam_started <= cam_started + 1;
            if (vi_x == HT - 1) begin
                vi_x <= 0;
                if (vi_y == VTC - 1) begin vi_y <= 0; cam_id <= (cam_id % 15) + 1; end else vi_y <= vi_y + 1;
            end else vi_x <= vi_x + 1;
        end
    end
    integer     vo_x = 0, vo_y = 0, dsp_started = 0;
    always @(posedge vout_clk) begin
        if (!dsp_run) begin vout_vs_n <= 1'b1; vout_de <= 1'b0; vo_x <= 0; vo_y <= 0; end
        else begin
            vout_vs_n <= !(vo_y == 0 && vo_x < 4);
            vout_de   <= (vo_y >= 1 && vo_y <= VAC && vo_x < HA);
            if (vo_y == 0 && vo_x == 0) dsp_started <= dsp_started + 1;
            if (vo_x == HT - 1) begin vo_x <= 0; if (vo_y == VTD - 1) vo_y <= 0; else vo_y <= vo_y + 1; end
            else vo_x <= vo_x + 1;
        end
    end
    // ---- display capture and frame checker
    reg  [15:0] disp_buf [0:NPIX-1];
    integer     dc = 0, fr_cam = 0;                        // pixels captured, camera frames completed when this display frame started
    integer     last_fid = 0, frames_ok = 0, frames_bad = 0, frames_empty = 0, frames_skipped = 0, frames_seen = 0;
    integer     disp_skip = 0;                             // display frames not judged (start-up, stall, reset)
    integer     disp_min_cam = 1;                          // frames are judged only once this many camera frames have completed
    integer     fid_hist [0:15];
    integer     di;
    initial for (di = 0; di < 16; di = di + 1) fid_hist[di] = 0;
    function integer id_of(input integer n);                // camera frame number (1 based) -> pixel id
        begin id_of = (n <= 0) ? 0 : (((n - 1) % 15) + 1); end
    endfunction
    task automatic check_disp_frame;
        integer i, bad, fid, ok_id, zero;
        begin
            frames_seen = frames_seen + 1;
            fid = disp_buf[0][15:12];
            bad = 0; zero = 0;
            if (fid == 0) begin for (i = 0; i < NPIX; i = i + 1) if (disp_buf[i] !== 16'd0) bad = bad + 1; end
            else for (i = 0; i < NPIX; i = i + 1) if (disp_buf[i] !== pat(fid, i % HA, i / HA)) bad = bad + 1;
            fid_hist[fid] = fid_hist[fid] + 1;
            if (disp_skip > 0 || fr_cam < disp_min_cam) begin if (disp_skip > 0) disp_skip = disp_skip - 1; frames_skipped = frames_skipped + 1; end   // start-up: slot 0 is read while it is still being written
            else begin
                tb_p10_ddr.ckx(`C_V_PIXELS, dc == NPIX, {dc[15:0], NPIX[15:0]});
                tb_p10_ddr.ckx(`C_V_FRAME, bad == 0, {bad[15:0], 12'd0, fid[3:0], fr_cam[15:0]});
                ok_id = (fid == id_of(fr_cam)) || (fid == id_of(fr_cam - 1)) || (fr_cam <= 1 && fid == 0);
                tb_p10_ddr.ckx(`C_V_SEQ, ok_id, {fid[7:0], fr_cam[15:0]});
                tb_p10_ddr.ckx(`C_V_SEQ, (fid == last_fid) || (fid == (last_fid % 15) + 1) || last_fid == 0, {fid[7:0], last_fid[7:0]});
                if (bad == 0) frames_ok = frames_ok + 1; else frames_bad = frames_bad + 1;
                if (fid == 0) frames_empty = frames_empty + 1;
            end
            last_fid = fid;
        end
    endtask
    always @(posedge vout_clk) begin
        if (dsp_run && vm_rst_n) begin
            if (vm_den === 1'b1) begin if (dc < NPIX) disp_buf[dc] = vm_pix; dc = dc + 1; end
            if (vo_y == 0 && vo_x == 40) begin                          // the previous display frame is complete (blanking line): judge it, start the next
                if (dsp_started > 1) check_disp_frame;
                dc = 0; fr_cam = (cam_started > 0) ? cam_started - 1 : 0;
            end
        end
    end
    // ---- V2 monitors on both sides of the subsystem (flags are the protocol-error summary of the V2 shell)
    reg         mon_en = 1'b0, mon_clr = 1'b0;
    wire [5:0]  mv_flags, mm_flags;
    wire [2:0]  mv_obs, mm_obs;
    wire [31:0] mv_sl, mv_sc, mv_sg, mv_so, mm_sl, mm_sc, mm_sg, mm_so, mv_lsum, mv_lcnt, mm_lsum, mm_lcnt, mv_wr, mv_ww, mm_wr, mm_ww;
    wire [15:0] mv_lmin, mv_lmax, mm_lmin, mm_lmax, mv_wc, mm_wc;
    eits_vid_ddr_mon #(.WIN_LOG2(14)) u_mon_v (
        .clk(clk), .en(mon_en), .clr(mon_clr),
        .cmd(vfb_cmd), .cmd_en(vfb_cmd_en), .addr(vfb_addr), .cmd_ready(vfb_cmd_ready),
        .wr_data_en(vfb_wr_data_en), .wr_data_rdy(vfb_wr_data_rdy), .wr_data_end(vsel ? vm_wend : vfb_wr_data_en), .wr_data_mask(vfb_wr_data_mask),
        .rd_data_valid(vfb_rd_data_valid), .rd_data_end(vfb_rd_data_end),
        .flags(mv_flags), .obs(mv_obs), .skew_lead(mv_sl), .skew_coinc(mv_sc), .skew_lag(mv_sg), .skew_other(mv_so),
        .lat_min(mv_lmin), .lat_max(mv_lmax), .lat_sum(mv_lsum), .lat_cnt(mv_lcnt), .win_rd(mv_wr), .win_wr(mv_ww), .win_cnt(mv_wc));
    eits_vid_ddr_mon #(.WIN_LOG2(14)) u_mon_m (
        .clk(clk), .en(mon_en), .clr(mon_clr),
        .cmd(env.m_cmd), .cmd_en(env.m_cmd_en), .addr(env.m_a_dut), .cmd_ready(env.r_cmd_ready),
        .wr_data_en(env.m_wen), .wr_data_rdy(env.r_wr_data_rdy), .wr_data_end(env.m_wend), .wr_data_mask(env.s_wmask),
        .rd_data_valid(env.d_rd_data_valid), .rd_data_end(env.d_rd_data_end),
        .flags(mm_flags), .obs(mm_obs), .skew_lead(mm_sl), .skew_coinc(mm_sc), .skew_lag(mm_sg), .skew_other(mm_so),
        .lat_min(mm_lmin), .lat_max(mm_lmax), .lat_sum(mm_lsum), .lat_cnt(mm_lcnt), .win_rd(mm_wr), .win_wr(mm_ww), .win_cnt(mm_wc));
    task automatic mon_restart;
        begin
            @(posedge clk); #1 mon_clr = 1'b1; mon_en = 1'b1; @(posedge clk); #1 mon_clr = 1'b0;
        end
    endtask

    // ---- VFB model counters (cumulative): scenario code works with deltas
    integer vb_drop = 0, vb_under = 0, vb_unexp = 0, vb_img = 0, vb_rfo = 0, vb_stale = 0, vb_endbad = 0, vb_nocal = 0;
    task automatic vfb_snap;
        begin
            vb_drop = u_vfb.n_drop_full; vb_under = u_vfb.n_underrun; vb_unexp = u_vfb.n_rd_unexp; vb_img = u_vfb.n_drop_img;
            vb_rfo = u_vfb.n_rf_over; vb_stale = u_vfb.n_rd_stale; vb_endbad = u_vfb.n_rd_end_bad; vb_nocal = u_vfb.n_run_nocalib;
        end
    endtask
    task automatic vfb_counters_clean(input integer tag, input integer allow_dropunder);
        begin
            tb_p10_ddr.ckx(`C_V_UNEXP, (u_vfb.n_rd_unexp - vb_unexp) == 0 && (u_vfb.n_rf_over - vb_rfo) == 0, {tag[15:0], 16'd1});
            tb_p10_ddr.ckx(`C_V_UNEXP, (u_vfb.n_rd_end_bad - vb_endbad) == 0 && (u_vfb.n_run_nocalib - vb_nocal) == 0, {tag[15:0], 16'd2});
            if (!allow_dropunder) begin
                tb_p10_ddr.ckx(`C_V_DROP,  (u_vfb.n_drop_full - vb_drop) == 0 && (u_vfb.n_drop_img - vb_img) == 0, {tag[15:0], 16'd3});
                tb_p10_ddr.ckx(`C_V_UNDER, (u_vfb.n_underrun - vb_under) == 0, {tag[15:0], 16'd4});
                tb_p10_ddr.ckx(`C_V_UNEXP, (u_vfb.n_rd_stale - vb_stale) == 0, {tag[15:0], 16'd5});
            end
        end
    endtask
    task automatic mon_check(input integer tag);
        begin
            tb_p10_ddr.ckx(`C_VM_FLAGS, mv_flags === 6'd0, {tag[15:0], 10'd0, mv_flags});                 // VFB side: every flag
            tb_p10_ddr.ckx(`C_VM_FLAGS, mm_flags[4:0] === 5'd0, {tag[15:0], 10'd1, mm_flags});            // DDR side: protocol flags (bit 5 reported only)
            tb_p10_ddr.ckx(`C_VM_FLAGS, mv_obs[1:0] === 2'd0 && mm_obs[1:0] === 2'd0, {tag[15:0], 14'd2, mv_obs[1:0], mm_obs[1:0]});
        end
    endtask
    task mon_check_v(input integer tag);                    // VFB side only (the DDR side carries engine / CPU traffic: out-of-range flags are legitimate)
        begin
            tb_p10_ddr.ckx(`C_VM_FLAGS, mv_flags === 6'd0, {tag[15:0], 10'd0, mv_flags});
            tb_p10_ddr.ckx(`C_VM_FLAGS, mv_obs[1:0] === 2'd0 && mm_obs[1:0] === 2'd0, {tag[15:0], 14'd2, mv_obs[1:0], mm_obs[1:0]});
        end
    endtask
    // ---- run helpers
    task automatic vfb_start(input integer cam_on, input integer dsp_on);
        begin
            vsel = 1'b1; vm_rst_n = 1'b1;
            repeat (20) @(posedge clk);
            dc = 0; last_fid = 0; disp_skip = 0; disp_min_cam = 1; cam_id = 1; vi_x = 0; vi_y = 0; vo_x = 0; vo_y = 0;
            cam_run = (cam_on != 0); dsp_run = (dsp_on != 0);
        end
    endtask
    task automatic vfb_stop;
        integer w;
        begin
            cam_run = 1'b0; dsp_run = 1'b0;
            repeat (400) @(posedge clk);
            settle(2000);
            vm_rst_n = 1'b0; vsel = 1'b0;
            repeat (10) @(posedge clk);
            vmon_flush;
            repeat (4) @(posedge clk);
            // the VFB behavioural model has been reset: nothing it left in flight may remain open at the DUT
        end
    endtask
    task automatic wait_cam_frames(input integer n, input integer tmo);
        integer w;
        begin
            w = 0; while (cam_started < n && w < tmo) begin @(posedge clk); w = w + 1; end
            if (cam_started < n) tb_p10_ddr.ckx(`C_T_VFB, 1'b0, {cam_started[15:0], n[15:0]});
        end
    endtask
    // clean loop: camera frames in a three-slot ring with wrap, display at twice the rate
    task automatic g2_clean(input integer nframes);
        integer base;
        begin
            vfb_snap; mon_restart; cam_started = 0; dsp_started = 0; frames_ok = 0; frames_bad = 0; frames_empty = 0; frames_skipped = 0; frames_seen = 0;
            vfb_start(1, 1);
            disp_skip = 1;                                    // the first display frame is the half-built start-up frame
            wait_cam_frames(nframes + 1, (nframes + 2) * VTC * HT * 2);
            repeat (3 * HT) @(posedge clk);
            tb_p10_ddr.ckx(`C_V_SEQ, frames_ok >= 2 * (nframes - 2), {frames_ok[15:0], nframes[15:0]});
            tb_p10_ddr.ckx(`C_V_SEQ, last_fid >= 1, last_fid);
            $display("MEAS G2 V2-monitor read latency L (first read of a burst: command accepted -> data valid): VFB side min=%0d max=%0d mean=%0d n=%0d | DDR side (the model, 9..21 configured) min=%0d max=%0d mean=%0d n=%0d | subsystem adds %0d cycles at the mean",
                     mv_lmin, mv_lmax, (mv_lcnt != 0) ? mv_lsum / mv_lcnt : 0, mv_lcnt, mm_lmin, mm_lmax, (mm_lcnt != 0) ? mm_lsum / mm_lcnt : 0, mm_lcnt,
                     ((mv_lcnt != 0) ? mv_lsum / mv_lcnt : 0) - ((mm_lcnt != 0) ? mm_lsum / mm_lcnt : 0));
            $display("MEAS G2 V2-monitor window: VFB side reads=%0d writes=%0d per 2^14 cycles ; flags VFB=%b DDR=%b ; skew (coinc/lead/lag/other) VFB side %0d/%0d/%0d/%0d DDR side %0d/%0d/%0d/%0d",
                     mv_wr, mv_ww, mv_flags, mm_flags, mv_sc, mv_sl, mv_sg, mv_so, mm_sc, mm_sl, mm_sg, mm_so);
            vfb_stop;
            vfb_counters_clean(500, 0);
            mon_check(500);
            finish_check(500, 0);
            if (tb_p10_ddr.verbose) $display("INFO g2_clean frames ok=%0d bad=%0d empty=%0d seen=%0d lastid=%0d vin_frames=%0d vout_frames=%0d wr_beats=%0d rd_beats=%0d rd_stale=%0d",
                frames_ok, frames_bad, frames_empty, frames_seen, last_fid, u_vfb.vin_frames, u_vfb.vout_frames, u_vfb.n_wr_beats, u_vfb.n_rd_beats, u_vfb.n_rd_stale);
        end
    endtask

    // 100 us DDR3 stall in the middle of a camera frame (the model stops accepting commands): the VFB may drop / underrun (counted by its own
    // counters), the DUT must lose / duplicate nothing, stay error free and recover; frames written after the stall must be clean
    task automatic g2_stall(input integer nframes);
        integer w, b_drop, b_under;
        begin
            vfb_snap; mon_restart; cam_started = 0; dsp_started = 0; frames_ok = 0; frames_bad = 0; frames_empty = 0; frames_skipped = 0; frames_seen = 0;
            vfb_start(1, 1); disp_skip = 1;
            wait_cam_frames(3, 6 * VTC * HT * 2);
            w = 0; while (!(vi_y == 12 && vi_x > 600) && w < 400000) begin @(posedge clk); w = w + 1; end
            b_drop = u_vfb.n_drop_full; b_under = u_vfb.n_underrun;
            env.u_model.stall_all = 1'b1;
            repeat (10000) @(posedge clk);
            env.u_model.stall_all = 1'b0;
            repeat (400) @(posedge clk);
            tb_p10_ddr.ckx(`C_V_STALL_RECOV, (u_vfb.n_drop_full - b_drop) > 0 && (u_vfb.n_underrun - b_under) > 0, {u_vfb.n_drop_full[15:0] - b_drop[15:0], u_vfb.n_underrun[15:0] - b_under[15:0]});   // the stall was long enough to hurt (as in the V2 harness)
            disp_min_cam = cam_started + 1;                       // frames of the camera frame being written are damaged; judge from the next completed one
            wait_cam_frames(cam_started + 2 + nframes, (nframes + 4) * VTC * HT * 2);
            // from here on nothing may be lost any more
            b_drop = u_vfb.n_drop_full; b_under = u_vfb.n_underrun; vb_stale = u_vfb.n_rd_stale;
            wait_cam_frames(cam_started + 2, 4 * VTC * HT * 2);
            repeat (3 * HT) @(posedge clk);
            tb_p10_ddr.ckx(`C_V_STALL_RECOV, (u_vfb.n_drop_full - b_drop) == 0 && (u_vfb.n_underrun - b_under) == 0 && (u_vfb.n_rd_stale - vb_stale) == 0, {u_vfb.n_drop_full[15:0] - b_drop[15:0], u_vfb.n_underrun[15:0] - b_under[15:0]});
            tb_p10_ddr.ckx(`C_V_STALL_RECOV, frames_ok >= 2 && frames_bad == 0, {frames_ok[15:0], frames_bad[15:0]});
            vfb_stop;
            vfb_counters_clean(510, 1);
            mon_check(510);
            finish_check(510, 0);
        end
    endtask
    // DDR-side reset (subsystem + DDR model + VFB, as the V2 shell does) in the middle of a camera frame
    task automatic g2_reset(input integer nframes);
        integer w, b_drop, b_under;
        begin
            vfb_snap; mon_restart; cam_started = 0; dsp_started = 0; frames_ok = 0; frames_bad = 0; frames_empty = 0; frames_skipped = 0; frames_seen = 0;
            vfb_start(1, 1); disp_skip = 1;
            wait_cam_frames(3, 6 * VTC * HT * 2);
            w = 0; while (!(vi_y == 10 && vi_x > 300) && w < 400000) begin @(posedge clk); w = w + 1; end
            abort_all = 1'b1;
            @(posedge clk); #1; rst_n = 1'b0; hresetn = 1'b0; arst_n = 1'b0; vm_rst_n = 1'b0; obs_en = 1'b0;
            repeat (12) @(posedge clk);
            #1 rst_n = 1'b1; hresetn = 1'b1;
            repeat (20) @(posedge clk);
            #1 arst_n = 1'b1;
            repeat (20) @(posedge clk);
            #1 vm_rst_n = 1'b1;                                   // the VFB leaves reset only after the DDR is calibrated (n_run_nocalib must stay 0)
            vmon_flush; env.flush_all; abort_all = 1'b0; repeat (4) @(posedge clk); obs_en = 1'b1;
            vfb_snap_all_after_reset;
            disp_min_cam = cam_started + 2;
            wait_cam_frames(cam_started + 2 + nframes, (nframes + 5) * VTC * HT * 2);
            b_drop = u_vfb.n_drop_full; b_under = u_vfb.n_underrun; vb_stale = u_vfb.n_rd_stale;
            wait_cam_frames(cam_started + 2, 4 * VTC * HT * 2);
            repeat (3 * HT) @(posedge clk);
            tb_p10_ddr.ckx(`C_V_RST_RECOV, (u_vfb.n_drop_full - b_drop) == 0 && (u_vfb.n_underrun - b_under) == 0 && (u_vfb.n_rd_stale - vb_stale) == 0, {u_vfb.n_drop_full[15:0] - b_drop[15:0], u_vfb.n_underrun[15:0] - b_under[15:0]});
            tb_p10_ddr.ckx(`C_V_RST_RECOV, frames_ok >= 2 && frames_bad == 0, {frames_ok[15:0], frames_bad[15:0]});
            vfb_stop;
            tb_p10_ddr.ckx(`C_V_UNEXP, (u_vfb.n_rd_end_bad - vb_endbad) == 0 && (u_vfb.n_run_nocalib - vb_nocal) == 0, {u_vfb.n_rd_end_bad[15:0], u_vfb.n_run_nocalib[15:0]});
            mon_check_v(520);
            finish_check(520, 0);
        end
    endtask
    task vfb_snap_all_after_reset;
        begin vb_endbad = u_vfb.n_rd_end_bad; vb_nocal = u_vfb.n_run_nocalib; end
    endtask


    // ============================================================================================================================
    // G4: multi-master traffic on client 2 / 3 through the DMA channels
    // ============================================================================================================================
    // read-back chain: same addresses / lengths as the write chain that starts at descriptor wb (n descriptors)
    task automatic copy_chain_as_read(input [7:0] wb, input [7:0] rb, input integer n);
        integer d; reg [7:0] fl, nx;
        begin
            for (d = 0; d < n; d = d + 1) begin
                fl = (d == n - 1) ? 8'h04 : 8'h00; nx = (d == n - 1) ? 8'hFF : (rb + d + 1);
                dma_prog(rb + d, dt_a[wb + d], dt_l[wb + d], fl, nx);
            end
        end
    endtask
    task automatic g4_roundtrip(input integer rounds);
        integer r, nd, mode;
        begin
            for (r = 0; r < rounds; r = r + 1) begin
                mode = r % 3;
                st_pct = (mode == 0) ? 100 : (mode == 1) ? 40 : 15;
                ld_pct = (mode == 0) ? 100 : (mode == 1) ? 55 : 20;
                nd = 3 + (r % 5);
                build_chain(8'd128, nd, 1, 256, area_base(r % 8), 17, 1'b1, 1);
                dma_run_wr(8'd128, 400000, 1'b0);
                copy_chain_as_read(8'd128, 8'd0, nd);
                dma_run_rd(8'd0, 400000, 1'b0);
                finish_check(600 + r, 0);
            end
            st_pct = 100; ld_pct = 100;
        end
    endtask
    // read channel and write channel running together, both at full rate, different areas; read area pre-filled
    task automatic g4_concurrent(input integer rounds);
        integer r, nd, irq0, irq_err_base;
        begin
            irq_err_base = n_irq_err;
            for (r = 0; r < rounds; r = r + 1) begin
                st_pct = 100; ld_pct = 100;
                build_chain(8'd128, 8, 64, 64, area_base(1), 17, 1'b1, 1);              // fill 8 x 2 KiB of the weight stage
                dma_run_wr(8'd128, 100000, 1'b0);
                st_pct = 100 - 25 * (r % 3); ld_pct = 100 - 30 * (r % 3);
                nd = dma_cc ? (6 + (r % 4)) : 1;                                          // F1: single descriptors when both channels run (see g4_chain_collide)
                build_chain(8'd192, nd, 1, 128, area_base(0) + 32'h8000 * (r % 2), 15, 1'b1, 1);
                build_chain(8'd0, nd, 1, 128, area_base(1), 17, 1'b0, 1);
                irq0 = n_irq_done; dma_irq_check = 1'b0;
                fork
                    dma_run_wr(8'd192, 400000, 1'b0);
                    dma_run_rd(8'd0, 400000, 1'b0);
                join
                dma_irq_check = 1'b1;
                tb_p10_ddr.ckx(`C_D_IRQ, (n_irq_done - irq0) == 2 && n_irq_err == irq_err_base, {n_irq_done[15:0] - irq0[15:0], n_irq_err[15:0]});
                finish_check(620 + r, 0);
            end
            st_pct = 100; ld_pct = 100;
        end
    endtask
    // irq flag accounting: pulses == descriptors with the irq flag
    task automatic g4_irq_flags;
        integer k;
        begin
            ld_pct = 100; st_pct = 100;
            for (k = 0; k < 4; k = k + 1) begin
                dma_prog(8'd0, area_base(1) + 32'h000, 16'd3, (k == 1) ? 8'h04 : 8'h00, 8'd1);
                dma_prog(8'd1, area_base(1) + 32'h100, 16'd2, (k == 2) ? 8'h00 : 8'h04, 8'd2);
                dma_prog(8'd2, area_base(1) + 32'h200, 16'd5, 8'h00, 8'd3);
                dma_prog(8'd3, area_base(1) + 32'h300, 16'd1, (k == 3) ? 8'h04 : 8'h04, 8'hFF);
                dma_run_rd(8'd0, 20000, 1'b0);
                dma_prog(8'd128, area_base(0) + 32'h000, 16'd3, (k == 1) ? 8'h05 : 8'h01, 8'd129);
                dma_prog(8'd129, area_base(0) + 32'h100, 16'd2, (k == 2) ? 8'h01 : 8'h05, 8'd130);
                dma_prog(8'd130, area_base(0) + 32'h200, 16'd5, 8'h01, 8'd131);
                dma_prog(8'd131, area_base(0) + 32'h300, 16'd1, 8'h05, 8'hFF);
                dma_run_wr(8'd128, 20000, 1'b0);
            end
            finish_check(640, 0);
        end
    endtask
    // invalid descriptors: channel error + irq_error, nothing issued for them, valid descriptors before them still run, recovery afterwards
    task automatic g4_errors;
        integer k;
        begin
            ld_pct = 100; st_pct = 100;
            for (k = 0; k < 6; k = k + 1) begin
                case (k)
                    0: dma_prog(8'd0, area_base(1), 16'd0, 8'h04, 8'hFF);                         // len = 0
                    1: dma_prog(8'd0, area_base(1) + 32'h10, 16'd4, 8'h04, 8'hFF);                // address not a multiple of 32
                    default: begin
                        dma_prog(8'd0, area_base(1) + 32'h40, 16'd3, 8'h04, 8'd1);                // valid first descriptor
                        dma_prog(8'd1, area_base(1) + (k == 2 ? 32'h1 : 32'h0), (k == 3) ? 16'd0 : 16'd2, 8'h04, (k == 5) ? 8'd2 : 8'hFF);
                        dma_prog(8'd2, area_base(1) + 32'h80, 16'd2, 8'h04, 8'hFF);               // must not run after the error
                        if (k == 4) dma_prog(8'd1, area_base(1) + 32'h18, 16'd2, 8'h04, 8'hFF);
                        if (k == 5) dma_prog(8'd1, area_base(1) + 32'h20, 16'd1, 8'h04, 8'd2);
                    end
                endcase
                dma_run_rd(8'd0, 20000, (k != 5));
                dma_prog(8'd8, area_base(1) + 32'h40, 16'd6, 8'h04, 8'hFF);                       // recovery: a valid chain right afterwards
                dma_run_rd(8'd8, 20000, 1'b0);
                // write channel
                case (k)
                    0: dma_prog(8'd128, area_base(0), 16'd0, 8'h05, 8'hFF);
                    1: dma_prog(8'd128, area_base(0) + 32'h10, 16'd4, 8'h05, 8'hFF);
                    default: begin
                        dma_prog(8'd128, area_base(0) + 32'h40, 16'd3, 8'h05, 8'd129);
                        dma_prog(8'd129, area_base(0) + (k == 2 ? 32'h1 : 32'h0), (k == 3) ? 16'd0 : 16'd2, 8'h05, (k == 5) ? 8'd130 : 8'hFF);
                        dma_prog(8'd130, area_base(0) + 32'h80, 16'd2, 8'h05, 8'hFF);
                        if (k == 4) dma_prog(8'd129, area_base(0) + 32'h18, 16'd2, 8'h05, 8'hFF);
                        if (k == 5) dma_prog(8'd129, area_base(0) + 32'h20, 16'd1, 8'h05, 8'd130);
                    end
                endcase
                dma_run_wr(8'd128, 20000, (k != 5));
                dma_prog(8'd136, area_base(0) + 32'h40, 16'd6, 8'h05, 8'hFF);
                dma_run_wr(8'd136, 20000, 1'b0);
                finish_check(650 + k, 0);
            end
        end
    endtask
    // read-channel watchdog: the DDR stops accepting commands, the descriptor is aborted after TIMEOUT cycles without progress,
    // late data is drained and ignored, the channel works again
    task automatic g4_timeout_rd;
        integer w, ch_irq, irq0, irqe0;
        begin
            ld_pct = 100;
            env.u_model.stall_all = 1'b1;
            dma_prog(8'd0, area_base(1) + 32'h40, 16'd5, 8'h04, 8'hFF);
            chain_register(1'b0, 8'd0, ld_exp, ch_irq);
            ld_got = 0; irqe0 = n_irq_err; irq0 = n_irq_done;
            dma_go(1'b0, 8'd0);
            repeat (4) @(posedge clk); clear_seen(1'b0);
            w = 0; while (!(dma_ch2_error === 1'b1) && w < 8000) begin @(posedge clk); w = w + 1; end
            tb_p10_ddr.ckx(`C_D_TIMEOUT, (dma_ch2_error === 1'b1) && w > 2000 && w < 6000, w);            // TIMEOUT parameter: 4096 cycles without progress
            repeat (4) @(posedge clk);
            tb_p10_ddr.ckx(`C_D_TIMEOUT, (dma_ch2_busy !== 1'b1) && (n_irq_err - irqe0) == 1 && (n_irq_done - irq0) == 0, {n_irq_err[15:0] - irqe0[15:0], n_irq_done[15:0] - irq0[15:0]});
            tb_p10_ddr.ckx(`C_D_TIMEOUT, ld_got == 0, ld_got);
            repeat (200) @(posedge clk);
            env.u_model.stall_all = 1'b0;                              // the late commands now reach the memory, the data is dropped by the DMA
            repeat (200) @(posedge clk);
            tb_p10_ddr.ckx(`C_D_TIMEOUT, ld_got == 0, {32'd1, ld_got[31:0]});                               // no late beat may reach the stream
            settle(200);
            env.drop_client(2); ldl_rp = ldl_wp; ld_exp = 0; ld_got = 0;
            dma_prog(8'd1, area_base(1) + 32'h40, 16'd7, 8'h04, 8'hFF);
            dma_run_rd(8'd1, 20000, 1'b0);                              // recovery without a reset
            finish_check(660, 0);
        end
    endtask
    // write-channel watchdog (documented: a write-channel error may leave a partial request: recover with a reset)
    task automatic g4_timeout_wr;
        integer w, ch_irq, irqe0;
        begin
            st_pct = 100;
            env.u_model.stall_all = 1'b1;
            dma_prog(8'd128, area_base(0) + 32'h40, 16'd5, 8'h05, 8'hFF);
            chain_register(1'b1, 8'd128, st_exp, ch_irq);
            st_got = 0; irqe0 = n_irq_err;
            dma_go(1'b1, 8'd128); st_todo = st_exp;
            repeat (4) @(posedge clk); clear_seen(1'b1);
            w = 0; while (!(dma_ch3_error === 1'b1) && w < 8000) begin @(posedge clk); w = w + 1; end
            tb_p10_ddr.ckx(`C_D_TIMEOUT, (dma_ch3_error === 1'b1) && w > 2000 && w < 6000, w);
            repeat (4) @(posedge clk);
            tb_p10_ddr.ckx(`C_D_TIMEOUT, (dma_ch3_busy !== 1'b1) && (n_irq_err - irqe0) == 1, n_irq_err[15:0] - irqe0[15:0]);
            st_todo = 0;
            env.u_model.stall_all = 1'b0;
            repeat (400) @(posedge clk);
            settle(200);
            // documented recovery: subsystem reset (everything is reset together with the DDR model)
            err_allow = 5'd0;
            do_reset(6, 20);
            finish_check(661, 0);
        end
    endtask

    // ------------------------------------------------------------------------------------------------------------------------
    // F1 reproduction: both channels running chained descriptors, the second channel started `off` cycles after the first.  The INTERFACE
    // states two independent channels; a chained next-descriptor fetch that coincides with the other channel's start must not lose the fetch.
    // wrchain=1: write channel runs a 5-descriptor chain, else a single descriptor; the read channel always runs a 6-descriptor chain; start order swept both ways.
    // ------------------------------------------------------------------------------------------------------------------------
    integer cc_hangs = 0;
    task g4_chain_collide(input integer off_lo, input integer off_hi, input integer write_first);
        integer off, k, w, ok, ch_irq;
        begin
            for (off = off_lo; off <= off_hi; off = off + 1) begin
                ld_pct = 70; st_pct = 70;
                for (k = 0; k < 6; k = k + 1) dma_prog(k[7:0], area_base(1) + 32'h100 * k, 16'd10, (k == 5) ? 8'h04 : 8'h00, (k == 5) ? 8'hFF : (k + 1));
                for (k = 0; k < 5; k = k + 1) dma_prog(8'd128 + k, area_base(0) + 32'h100 * k, 16'd7, (k == 4) ? 8'h05 : 8'h01, (k == 4) ? 8'hFF : (8'd128 + k + 1));
                chain_register(1'b0, 8'd0, ld_exp, ch_irq); ld_got = 0;
                chain_register(1'b1, 8'd128, st_exp, ch_irq); st_got = 0; st_prev_acc = -1;
                clear_seen(1'b0);
                clear_seen(1'b1);
                if (write_first == 0) begin
                    dma_go(1'b0, 8'd0); repeat (off) @(posedge clk); dma_go(1'b1, 8'd128); st_todo = st_exp;
                end else begin
                    dma_go(1'b1, 8'd128); st_todo = st_exp; repeat (off) @(posedge clk); dma_go(1'b0, 8'd0);
                end
                w = 0;
                while ((ld_got < ld_exp || st_got < st_exp || dma_ch2_busy === 1'b1 || dma_ch3_busy === 1'b1) && w < 4000) begin @(posedge clk); w = w + 1; end
                ok = (w < 4000);
                tb_p10_ddr.ckx(`C_D_CONCUR, ok, {off[15:0], write_first[15:0], ld_got[15:0], st_got[15:0]});
                if (!ok) begin
                    $display("INFO F1 hang: second channel started %0d cycles %0s the first: read beats %0d/%0d write beats %0d/%0d, ch2 busy=%b ch3 busy=%b status=%h (no error, no timeout)", off, write_first ? "after the write channel" : "after the read channel", ld_got, ld_exp, st_got, st_exp, dma_ch2_busy, dma_ch3_busy, dma_status);
                    cc_hangs = cc_hangs + 1;
                    st_todo = 0;
                    do_reset(6, 20);                                  // the only recovery
                end else finish_check(670 + off, 0);
            end
        end
    endtask


    // ============================================================================================================================
    // G7: address map (six engine / CPU areas plus VFB, 4 KiB straddles, bit 31 / bit 30 behaviour of INTERFACE.md 4.8)
    // ============================================================================================================================
    // distinct content at the same offset of every area, written by one master and read by the other; any alias is a wrong native address
    task automatic g7_alias(input integer rounds);
        integer a, r, o; reg [31:0] base, d_hi, d_lo;
        begin
            ld_pct = 100; st_pct = 100;
            for (r = 0; r < rounds; r = r + 1) begin
                o = 32'h2000 + (r << 9);
                for (a = 0; a < 8; a = a + 1) begin                        // DMA writes 4 beats at the same offset in every area
                    dma_prog(8'd128, area_base(a) + o, 16'd4, 8'h05, 8'hFF);
                    dma_run_wr(8'd128, 20000, 1'b0);
                end
                for (a = 0; a < 8; a = a + 1) begin                        // CPU writes one dword at offset + 0x400 in every area
                    d_hi = 32'hA11A_0000 + a * 256 + r; d_lo = 32'hB22B_0000 + a * 16 + r;
                    ahb_wr(area_base(a) + o + 32'h400, 3'd3, {d_hi, d_lo});
                end
                for (a = 7; a >= 0; a = a - 1) begin                       // read back crosswise, in the opposite order
                    ahb_rd(area_base(a) + o, 3'd3); ahb_rd(area_base(a) + o + 32'h18, 3'd3);
                    dma_prog(8'd0, area_base(a) + o + 32'h400, 16'd1, 8'h04, 8'hFF);
                    dma_run_rd(8'd0, 20000, 1'b0);
                    dma_prog(8'd1, area_base(a) + o, 16'd4, 8'h04, 8'hFF);
                    dma_run_rd(8'd1, 20000, 1'b0);
                end
                finish_check(700 + r, 0);
            end
        end
    endtask
    // requests that cross a 4 KiB boundary: 1..16 beats at consecutive 32 B addresses
    task automatic g7_straddle(input integer rounds);
        integer r, k, len, n; reg [31:0] a0, nx;
        begin
            ld_pct = 100; st_pct = 100;
            for (r = 0; r < rounds; r = r + 1) begin
                for (k = 1; k <= 15; k = k + 2) begin
                    len = k + 1 + (r % 2);                                       // crosses the boundary after k beats
                    if (len > 16) len = 16;
                    a0 = area_base((r + k) % 8) + 32'h1000 * (1 + (k % 4)) - 32 * k;
                    dma_wr_rd(a0, len);
                end
                // an engine-like walk: consecutive 1..16 beat segments over two 4 KiB boundaries
                nx = area_base(r % 8) + 32'h5000 - 32'h140; n = 0;
                for (k = 0; k < 24; k = k + 1) begin
                    len = 1 + ((k * 5 + r) % 16);
                    dma_prog(8'd128 + k, nx, len[15:0], 8'h01, (k == 23) ? 8'hFF : (8'd128 + k + 1));
                    nx = nx + 32 * len;
                end
                dma_prog(8'd128 + 23, dt_a[8'd128 + 23], dt_l[8'd128 + 23], 8'h05, 8'hFF);
                dma_run_wr(8'd128, 100000, 1'b0);
                for (k = 0; k < 24; k = k + 1) dma_prog(8'd0 + k, dt_a[8'd128 + k], dt_l[8'd128 + k], 8'h00, (k == 23) ? 8'hFF : (8'd0 + k + 1));
                dma_prog(8'd23, dt_a[8'd151], dt_l[8'd151], 8'h04, 8'hFF);
                dma_run_rd(8'd0, 100000, 1'b0);
                // CPU on both sides of the boundary
                a0 = area_base(r % 8) + 32'h3000;
                ahb_wr(a0 - 32'd8, 3'd3, 64'h1111_2222_3333_4444); ahb_wr(a0, 3'd3, 64'h5555_6666_7777_8888);
                ahb_rd(a0 - 32'd8, 3'd3); ahb_rd(a0, 3'd3); ahb_rd(a0 - 32'd4, 3'd2); ahb_rd(a0 + 32'd4, 3'd2);
                finish_check(710 + r, 0);
            end
        end
    endtask
    // bit 31 is dropped silently (alias of the same byte address below 2 GiB)
    task automatic g7_bit31;
        integer k; reg [31:0] x;
        begin
            ld_pct = 100; st_pct = 100;
            x = area_base(0) + 32'h3000;
            dma_prog(8'd128, x | 32'h8000_0000, 16'd3, 8'h05, 8'hFF); dma_run_wr(8'd128, 20000, 1'b0);     // write through the aliased address
            dma_prog(8'd0, x, 16'd3, 8'h04, 8'hFF); dma_run_rd(8'd0, 20000, 1'b0);                          // read at the plain address
            dma_prog(8'd1, x | 32'h8000_0000, 16'd3, 8'h04, 8'hFF); dma_run_rd(8'd1, 20000, 1'b0);          // and at the aliased one
            ahb_wr(x + 32'h100, 3'd3, 64'hFEED_FACE_CAFE_BEEF); ahb_rd((x + 32'h100) | 32'h8000_0000, 3'd3);
            ahb_wr((x + 32'h140) | 32'h8000_0000, 3'd3, 64'h0123_4567_89AB_CDEF); ahb_rd(x + 32'h140, 3'd3);
            ahb_wr((x + 32'h144) | 32'h8000_0000, 3'd2, 64'hAAAA_5555_0000_0000); ahb_rd(x + 32'h144, 3'd2);
            finish_check(720, 0);
        end
    endtask
    // bit 30 reaches mi_addr[28] (beyond a 1 GiB device: the native model counts it out of range); unmapped but valid addresses behave the same
    task automatic g7_bit30;
        reg [31:0] x;
        begin
            ld_pct = 100; st_pct = 100;
            env.allow_hi = 1'b1;
            x = 32'h4000_0000 + 32'h40;
            dma_prog(8'd0, x, 16'd3, 8'h04, 8'hFF); dma_run_rd(8'd0, 20000, 1'b0);                    // 3 reads out of range, data 0
            dma_prog(8'd128, x, 16'd3, 8'h05, 8'hFF); dma_run_wr(8'd128, 20000, 1'b0);                // 3 writes dropped
            dma_prog(8'd1, x, 16'd3, 8'h04, 8'hFF); dma_run_rd(8'd1, 20000, 1'b0);                    // still reads 0
            ahb_wr(32'hC000_0100, 3'd3, 64'h1234_5678_9ABC_DEF0); ahb_rd(32'hC000_0100, 3'd3);       // bit 31 dropped, bit 30 kept: out of range
            ahb_rd(32'h4000_0100, 3'd2);
            finish_check(721, 3 + 3 + 3 + 2 + 1);
            env.allow_hi = 1'b0;
            // unmapped addresses below 1 GiB: native address in range, model memory absent -> out of range for the model only
            dma_prog(8'd0, 32'h0FFF_FFE0, 16'd1, 8'h04, 8'hFF); dma_run_rd(8'd0, 20000, 1'b0);       // last beat of 1 GiB
            dma_prog(8'd128, 32'h0800_0000, 16'd2, 8'h05, 8'hFF); dma_run_wr(8'd128, 20000, 1'b0);
            ahb_rd(32'h1500_0040, 3'd3);
            finish_check(722, 1 + 2 + 1);
        end
    endtask


    // ============================================================================================================================
    // G8: resets in the middle of heavy traffic (everything on the DDR side is reset together with the DDR model, as the contract demands)
    // ============================================================================================================================
    task automatic traffic_on(input integer vfb, input integer load_pct);
        begin
            dma_irq_check = 1'b0;
            dr_lo = area_base(1); dr_wl = 17; dr_lmin = 1; dr_lmax = 16; dr_nd = 6;
            dw_lo = area_base(0); dw_wl = 17; dw_lmin = 1; dw_lmax = 16; dw_nd = 6;
            ld_pct = load_pct; st_pct = load_pct;
            ah_lo = area_base(5); ah_wl = 17; ah_wr_pct = 50; ah_gap = 0; ah_pipe_pct = 20; ah_bad_pct = 5;
            if (vfb) vs_on(50, 1, 5, 60, 60, 0, 128);
            dd_dr = 1'b1; dd_dw = 1'b1; dd_ah = 1'b1;
        end
    endtask
    // after a reset: queues empty, nothing stale appears, status outputs idle
    integer r_stale_cnt;
    task automatic idle_state_check(input integer tag, input integer n);
        integer k; reg stale;
        begin
            stale = 1'b0;
            for (k = 0; k < n; k = k + 1) begin
                @(posedge clk);
                if (vfb_rd_data_valid_dut === 1'b1 || dma_ld_valid_dut === 1'b1 || mi_cmd_en === 1'b1 || mi_wr_data_en === 1'b1 ||
                    mi_rd_data_valid === 1'b1 || dma_irq_done === 1'b1 || dma_irq_error === 1'b1) stale = 1'b1;
            end
            tb_p10_ddr.ckx(`C_R_STALE, !stale, tag);
            tb_p10_ddr.ckx(`C_R_QUEUES, client_busy === 5'd0 && client_credit === 40'h02_02_20_02_40, {tag[15:0], 11'd0, client_busy, client_credit[39:32]});
            tb_p10_ddr.ckx(`C_R_QUEUES, dma_ch2_busy === 1'b0 && dma_ch3_busy === 1'b0 && dma_ld_valid_dut === 1'b0 && dma_status[21:14] === 8'd0, {tag[15:0], dma_status[31:0]});
            tb_p10_ddr.ckx(`C_R_ERR, err === 5'd0 && dma_ch2_error === 1'b0 && dma_ch3_error === 1'b0, {tag[15:0], 11'd0, err});
            tb_p10_ddr.ckx(`C_R_QUEUES, hready_dut === 1'b1 && hresp_dut === 1'b0, {tag[15:0], 14'd0, hready_dut, hresp_dut});
            env.chk_closed(tag);
        end
    endtask
    reg dbg_trace = 1'b0;
    always @(posedge clk) if (dbg_trace) begin
        if (dma_desc_we || dma_start_valid || dma_st_valid || dma_irq_done || dma_irq_error || mi_cmd_en)
            $display("TRC %0d we=%b idx=%0d data=%h start=%b ch=%b sidx=%0d st_valid=%b st_ready=%b status=%h busy=%b mi_cmd_en=%b mi_cmd=%b addr=%h rst=%b", cyc, dma_desc_we, dma_desc_idx, dma_desc_data, dma_start_valid, dma_start_ch, dma_start_idx, dma_st_valid, dma_st_ready, dma_status, client_busy, mi_cmd_en, mi_cmd, mi_addr, rst_n);
    end
    // short functional proof after a reset: fresh data through every path
    task automatic post_reset_smoke(input integer tag);
        begin
            dma_irq_check = 1'b1;
            ld_pct = 100; st_pct = 100;
            dbg_trace = (tb_p10_ddr.verbose > 1 && tag == 811);
            dma_wr_rd(area_base(0) + 32'h6000, 9);
            dma_wr_rd(area_base(6) + 32'h6000, 3);
            ahb_wr(area_base(5) + 32'h6000, 3'd3, 64'h0123_4567_89AB_CDEF); ahb_rd(area_base(5) + 32'h6000, 3'd3);
            ahb_wr(area_base(5) + 32'h6004, 3'd2, 64'h5555_AAAA_0000_0000); ahb_rd(area_base(5) + 32'h6004, 3'd2);
            vfb_random(40, 50, 1, 5, 0, 0, 0, 64);
            finish_check(tag, 0);
        end
    endtask
    task automatic wait_daemons_idle;
        integer w;
        begin
            w = 0; while ((dr_busy || dw_busy || ah_busy) && w < 20000) begin @(posedge clk); w = w + 1; end
        end
    endtask
    // full reset of the DDR side (rst_n, hresetn and the DDR model) in the middle of traffic
    task automatic g8_full(input integer variant);
        integer t;
        begin
            traffic_on(1, (variant == 0) ? 90 : (variant == 1) ? 50 : 100);
            t = 1500 + variant * 977;
            if (tb_p10_ddr.verbose > 0) $display("INFO g8_full(%0d) traffic starts cyc=%0d", variant, cyc);
            repeat (t) @(posedge clk);
            if (tb_p10_ddr.verbose > 0) $display("INFO g8_full(%0d) reset at cyc=%0d dr_busy=%b dw_busy=%b ah_busy=%b", variant, cyc, dr_busy, dw_busy, ah_busy);
            // freeze the masters, reset, let the daemons observe abort_all
            abort_all = 1'b1; sv_run = 1'b0; sv_left = 0;
            @(posedge clk); #1; obs_en = 1'b0; rst_n = 1'b0; hresetn = 1'b0; arst_n = 1'b0;
            repeat (3 + variant) @(posedge clk);
            wait_daemons_idle;
            #1 rst_n = 1'b1; hresetn = 1'b1;
            repeat (20) @(posedge clk);
            #1 arst_n = 1'b1;
            repeat (10) @(posedge clk);
            dd_dr = 1'b0; dd_dw = 1'b0; dd_ah = 1'b0;
            reset_masters;
            env.flush_all;
            abort_all = 1'b0;
            repeat (4) @(posedge clk);
            obs_en = 1'b1;
            if (tb_p10_ddr.verbose > 0) $display("INFO g8_full(%0d) reset released cyc=%0d", variant, cyc);
            idle_state_check(800 + variant, 80);
            post_reset_smoke(810 + variant);
        end
    endtask
    // CPU side only: hresetn pulses while the AHB master is mid-transfer; the DDR side keeps running
    task automatic g8_hreset(input integer variant);
        integer k;
        begin
            dd_dr = 1'b0; dd_dw = 1'b0; vs_on(50, 1, 5, 60, 60, 0, 128);
            ah_lo = area_base(5); ah_wr_pct = 60; ah_pipe_pct = 0; ah_bad_pct = 0; ah_gap = 0; dd_ah = 1'b1;
            repeat (600 + 131 * variant) @(posedge clk);
            abort_all = 1'b1;
            @(posedge hclk); #1 hresetn = 1'b0;
            repeat (3 + variant) @(posedge hclk);
            #1 hresetn = 1'b1;
            repeat (30) @(posedge clk);
            dd_ah = 1'b0; wait_daemons_idle;
            hsel = 1'b0; htrans = 2'b00; hwrite = 1'b0;
            abort_all = 1'b0; obs_en = 1'b1;
            daemons_off;                                           // stops the VFB traffic as well
            // the aborted CPU transfer may or may not have reached the DDR (once at most): drop what is left of its expectations
            settle(100, 1'b1);
            env.drop_client(4);
            repeat (10) @(posedge clk);
            finish_check(820 + variant, 0);
            ahb_wr(area_base(5) + 32'h7000, 3'd3, 64'hDEAD_BEEF_0BAD_F00D); ahb_rd(area_base(5) + 32'h7000, 3'd3);
            ahb_rd(area_base(5) + 32'h7008, 3'd3);
            finish_check(830 + variant, 0);
        end
    endtask
    // DDR side only (rst_n + model) while the AHB side stays out of reset: the bridge must answer ERROR, not hang; everything works afterwards
    task automatic g8_ddr_only;
        integer w; reg [63:0] r; reg rs;
        begin
            obs_en = 1'b0; abort_all = 1'b1;
            @(posedge clk); #1; rst_n = 1'b0; arst_n = 1'b0;
            repeat (60) @(posedge clk);
            abort_all = 1'b0;
            // legal CPU read while the DDR side is in reset: AHB ERROR (documented), never a hang, never a DDR command
            @(posedge hclk); #1; hsel = 1'b1; htrans = 2'b10; haddr = area_base(5) + 32'h40; hwrite = 1'b0; hsize = 3'd3;
            @(posedge hclk); #1; hsel = 1'b0; htrans = 2'b00;
            w = 0; @(posedge hclk); while (hready !== 1'b1 && w < 400) begin @(posedge hclk); w = w + 1; end
            tb_p10_ddr.ckx(`C_R_ERR, w < 400 && hresp === 1'b1, {w[15:0], 15'd0, hresp});
            @(posedge hclk); @(posedge hclk);
            #1 rst_n = 1'b1;
            repeat (20) @(posedge clk);
            #1 arst_n = 1'b1;
            repeat (60) @(posedge clk);
            reset_masters; env.flush_all; obs_en = 1'b1;
            idle_state_check(840, 40);
            post_reset_smoke(841);
        end
    endtask


    // ============================================================================================================================
    // G3: load sweep.  VFB behavioural model (display read 3.456 M beats/s, camera write 1.728 M beats/s, real ratios) plus the
    // engine path (DMA read channel = client 2, DMA write channel = client 3) and the CPU window (client 4) offered load_pct of the
    // UI command slots in total.  The default model accepts at most ~75 % of the cycles (ready 200/256, refresh), so 95 % offered is
    // an overload point; the sweep is repeated against a model that accepts every cycle (P_CMD = P_DATA = 256, no refresh).
    // Checks: VFB never starves (no drop / underrun / unexpected return, bounded read latency), CPU transfers complete without
    // ERROR inside the AHB timeout, every scoreboard closes.  Measurements: per-client latency (min/mean/p99/max), beats per cycle.
    // ============================================================================================================================
    integer irq_b0;
    integer lp_cmd0, lp_wc0, lp_rc0, lp_cyc0, lp_c2, lp_c3, lp_c4r, lp_c4w, lp_c0, lp_c1;
    task automatic g3_point(input integer load_pct, input integer fast, input integer ncam);
        integer eng, cycles, ucmd, k;
        begin
            if (fast) model_cfg(0, 256, 256, 9, 21, 0); else model_default;
            eng = load_pct - 8; if (eng < 4) eng = 4;
            ld_pct = (eng * 2) / 3; if (ld_pct < 2) ld_pct = 2; if (ld_pct > 100) ld_pct = 100;
            st_pct = eng / 3;       if (st_pct < 2) st_pct = 2; if (st_pct > 100) st_pct = 100;
            dr_lo = area_base(1); dr_wl = 17; dr_lmin = 64; dr_lmax = 256; dr_nd = 1;
            dw_lo = area_base(0); dw_wl = 17; dw_lmin = 64; dw_lmax = 256; dw_nd = 1;
            ah_lo = area_base(5); ah_wl = 17; ah_wr_pct = 40; ah_gap = 0; ah_pipe_pct = 30; ah_bad_pct = 0;
            for (k = 0; k < HN; k = k + 1) hist_clear(k);
            vfb_snap; mon_restart; cam_started = 0; dsp_started = 0; frames_ok = 0; frames_bad = 0; frames_skipped = 0; frames_seen = 0;
            ahb_to = 0; dma_to2 = 0; dma_to3 = 0; irq_acc_exp = 0; irq_b0 = n_irq_done; dma_irq_check = 1'b0;
            vfb_start(1, 1); disp_skip = 1;
            repeat (30) @(posedge clk);
            lp_cyc0 = cyc; lp_wc0 = env.cn_wc; lp_rc0 = env.cn_rc; lp_c0 = env.cn_cl_rd[0]; lp_c1 = env.cn_cl_wr[1];
            lp_c2 = env.cn_cl_rd[2]; lp_c3 = env.cn_cl_wr[3]; lp_c4r = env.cn_cl_rd[4]; lp_c4w = env.cn_cl_wr[4];
            dd_dr = 1'b1; dd_dw = 1'b1; dd_ah = 1'b1;
            wait_cam_frames(ncam + 1, (ncam + 2) * VTC * HT * 2);
            cycles = cyc - lp_cyc0;
            lp_wc0 = env.cn_wc - lp_wc0; lp_rc0 = env.cn_rc - lp_rc0;
            lp_c0 = env.cn_cl_rd[0] - lp_c0; lp_c1 = env.cn_cl_wr[1] - lp_c1; lp_c2 = env.cn_cl_rd[2] - lp_c2;
            lp_c3 = env.cn_cl_wr[3] - lp_c3; lp_c4r = env.cn_cl_rd[4] - lp_c4r; lp_c4w = env.cn_cl_wr[4] - lp_c4w;
            daemons_off;
            vfb_stop;
            // contract checks
            vfb_counters_clean(900 + load_pct, 0);
            mon_check_v(900 + load_pct);
            tb_p10_ddr.ckx(`C_D_IRQ, (n_irq_done - irq_b0) <= irq_acc_exp && (irq_acc_exp - (n_irq_done - irq_b0)) <= (irq_acc_exp / 50 + 2), {n_irq_done[15:0] - irq_b0[15:0], irq_acc_exp[15:0]});   // one pin for two channels: coincident pulses merge
            dma_irq_check = 1'b1;
            tb_p10_ddr.ckx(`C_V_FRAME, frames_bad == 0 && frames_ok >= 2, {frames_ok[15:0], frames_bad[15:0], load_pct[15:0]});
            tb_p10_ddr.ckx(`C_L_PROGRESS, dr_chains > 0 && dw_chains > 0 && ah_xfers > 0 && ahb_to == 0 && dma_to2 == 0 && dma_to3 == 0, {dr_chains[15:0], dw_chains[15:0], ah_xfers[15:0]});
            tb_p10_ddr.ckx(`C_L_VFB_BOUND, h_max[0] <= 192 && h_cnt[0] > 100, {h_max[0][15:0], h_cnt[0][15:0], load_pct[15:0]});     // display reads never starve
            tb_p10_ddr.ckx(`C_L_CPU_BOUND, h_max[6] < 2048 && h_cnt[6] > 20, {h_max[6][15:0], h_cnt[6][15:0], load_pct[15:0]});          // CPU access inside the 1024-hclk AHB timeout
            finish_check(900 + load_pct, 0);
            // report
            ucmd = ((lp_wc0 + lp_rc0) * 1000) / cycles;
            $display("MEAS G3 load=%0d%% model=%0s cycles=%0d  accepted cmds/cycle=%0d.%03d  client beats/cycle(x1000): vfb_rd=%0d vfb_wr=%0d dma_rd=%0d dma_wr=%0d cpu_rd=%0d cpu_wr=%0d  offered ld=%0d%% st=%0d%%",
                     load_pct, fast ? "fast" : "default", cycles, ucmd / 1000, ucmd % 1000, (lp_c0 * 1000) / cycles, (lp_c1 * 1000) / cycles,
                     (lp_c2 * 1000) / cycles, (lp_c3 * 1000) / cycles, (lp_c4r * 1000) / cycles, (lp_c4w * 1000) / cycles, ld_pct, st_pct);
            hist_report("G3 VFB display read accept->data", 0);
            hist_report("G3 DMA read start->first beat", 2);
            hist_report("G3 DMA read start->last beat", 3);
            hist_report("G3 DMA write start->first beat", 4);
            hist_report("G3 DMA write start->done", 5);
            hist_report("G3 CPU transfer (UI cycles)", 6);
            hist_report("G3 client-3 stream inter-accept gap", 7);
            $display("MEAS G3 load=%0d%% model=%0s frames ok=%0d bad=%0d vfb drops=%0d underruns=%0d dma chains rd=%0d wr=%0d cpu xfers=%0d err=%0d",
                     load_pct, fast ? "fast" : "default", frames_ok, frames_bad, u_vfb.n_drop_full - vb_drop, u_vfb.n_underrun - vb_under, dr_chains, dw_chains, ah_xfers, ahb_err);
            dr_chains = 0; dw_chains = 0; ah_xfers = 0; ahb_err = 0;
        end
    endtask
    task automatic g3_sweep(input integer ncam, input integer with_fast);
        begin
            g3_point(50, 0, ncam);
            g3_point(75, 0, ncam);
            g3_point(95, 0, ncam);
            if (with_fast) begin
                g3_point(50, 1, ncam);
                g3_point(75, 1, ncam);
                g3_point(95, 1, ncam);
            end
            model_default;
        end
    endtask


    // ============================================================================================================================
    // G5: camera raw ring (client 3 through the write channel, behind a 512-beat FIFO) + VFB + engine read at saturation + CPU.
    // Spec T-05: client 3 must never stall longer than the 512-beat camera FIFO can absorb at 1.73 M beats/s.
    // The camera beats are produced by the same camera timing as the VFB input (16 pixels per beat, 24 x 80 beats per 50-line frame).
    // ============================================================================================================================
    reg  [255:0] cf_t;
    integer      cfk;
    reg          cf_en = 1'b0;
    always @(posedge vin_clk) begin
        if (cam_run && cf_en && vi_y >= 1 && vi_y <= VAC && vi_x < HA && (vi_x % 16) == 15) begin
            for (cfk = 0; cfk < 16; cfk = cfk + 1) cf_t[16 * cfk +: 16] = pat(cam_id, vi_x - 15 + cfk, vi_y - 1);
            cf_d[cf_wp % CFD] = cf_t; cf_wp = cf_wp + 1; cf_beats_in = cf_beats_in + 1;
            if (cf_wp - cf_rp > cf_max) cf_max = cf_wp - cf_rp;
            if (cf_wp - cf_rp > 512) cf_ovf = cf_ovf + 1;
        end
    end
    integer cam_chains = 0, cam_ptr = 0, cam_len, eng_chains = 0, eng_ptr = 0;
    reg     cam_dd = 1'b0, cam_busy = 1'b0, eng_wr_en = 1'b0;
    initial begin : dd_camera
        forever begin
            if (!cam_dd || abort_all || !rst_n) begin cam_busy = 1'b0; @(posedge clk); end
            else if ((cf_wp - cf_rp) >= 32 || ((cf_wp - cf_rp) > 0 && vi_y > VAC)) begin
                cam_busy = 1'b1;
                cam_len = ((cf_wp - cf_rp) >= 32) ? 32 : (cf_wp - cf_rp);
                dma_prog(8'd130, area_base(6) + cam_ptr, cam_len[15:0], 8'h05, 8'hFF);
                cam_ptr = (cam_ptr + 32 * cam_len) % 32'h20000;
                st_cam = 1'b1;
                dma_run_wr(8'd130, 200000, 1'b0);
                cam_chains = cam_chains + 1;
            end else if (eng_wr_en && (cf_wp - cf_rp) < 32 && !(vi_y > VAC && (cf_wp - cf_rp) > 0)) begin
                // engine write burst (16 beats, random data) on the same client 3 while the camera has nothing urgent; the camera takes the
                // channel again at the next descriptor boundary, so it waits for at most one engine burst
                cam_busy = 1'b1; st_cam = 1'b0;
                dma_prog(8'd131, area_base(0) + eng_ptr, 16'd16, 8'h05, 8'hFF);
                eng_ptr = (eng_ptr + 32 * 16) % 32'h20000;
                dma_run_wr(8'd131, 200000, 1'b0);
                eng_chains = eng_chains + 1;
                st_cam = 1'b1;
            end else begin cam_busy = 1'b0; @(posedge clk); end
        end
    end
    task automatic g5_point(input integer ncam, input integer fast);
        integer k, cyc0, w;
        begin
            if (fast) model_cfg(0, 256, 256, 9, 21, 0); else model_default;
            ld_pct = 100; st_pct = 100;
            dr_lo = area_base(1); dr_wl = 17; dr_lmin = 16; dr_lmax = 64; dr_nd = 1;
            ah_lo = area_base(5); ah_wl = 17; ah_wr_pct = 50; ah_gap = 0; ah_pipe_pct = 40; ah_bad_pct = 0;
            for (k = 0; k < HN; k = k + 1) hist_clear(k);
            cf_max = 0; cf_ovf = 0; cf_beats_in = 0; cam_wait_max = 0; cam_chains = 0; cam_ptr = 0;
            vfb_snap; mon_restart; cam_started = 0; dsp_started = 0; frames_ok = 0; frames_bad = 0; frames_skipped = 0; frames_seen = 0;
            ahb_to = 0; dma_to2 = 0; dma_to3 = 0; irq_acc_exp = 0; irq_b0 = n_irq_done; dma_irq_check = 1'b0;
            cf_en = 1'b1; cf_wp = 0; cf_rp = 0; st_cam = 1'b1; cam_dd = 1'b1; eng_wr_en = 1'b1; eng_chains = 0; eng_ptr = 0;
            vfb_start(1, 1); disp_skip = 1;
            dd_dr = 1'b1; dd_ah = 1'b1;
            wait_cam_frames(ncam + 1, (ncam + 2) * VTC * HT * 2);
            cam_dd = 1'b0; eng_wr_en = 1'b0; dd_dr = 1'b0; dd_ah = 1'b0;
            w = 0; while ((cam_busy || dr_busy || ah_busy) && w < 400000) begin @(posedge clk); w = w + 1; end
            cf_en = 1'b0;
            // drain what the camera had queued (frame end flush)
            w = 0; while ((cf_wp - cf_rp) > 0 && w < 20000) begin
                cam_dd = 1'b1; repeat (200) @(posedge clk); w = w + 200;
            end
            cam_dd = 1'b0; w = 0; while (cam_busy && w < 100000) begin @(posedge clk); w = w + 1; end
            st_cam = 1'b0;
            vfb_stop;
            vfb_counters_clean(950, 0);
            mon_check_v(950);
            tb_p10_ddr.ckx(`C_D_IRQ, (n_irq_done - irq_b0) <= irq_acc_exp && (irq_acc_exp - (n_irq_done - irq_b0)) <= (irq_acc_exp / 50 + 2), {n_irq_done[15:0] - irq_b0[15:0], irq_acc_exp[15:0]});   // one pin for two channels: coincident pulses merge
            dma_irq_check = 1'b1;
            tb_p10_ddr.ckx(`C_V_FRAME, frames_bad == 0 && frames_ok >= 2, {frames_ok[15:0], frames_bad[15:0]});
            tb_p10_ddr.ckx(`C_L_FIFO_MARGIN, cf_ovf == 0 && cf_max < 256, {cf_max[15:0], cf_ovf[15:0], cf_beats_in[15:0]});          // < 512 with a 50 % margin
            tb_p10_ddr.ckx(`C_L_FIFO_MARGIN, (cf_wp - cf_rp) == 0 && cf_beats_in > 1000, {cf_wp[15:0] - cf_rp[15:0], cf_beats_in[15:0]});
            tb_p10_ddr.ckx(`C_L_PROGRESS, dr_chains > 0 && cam_chains > 0 && ah_xfers > 0 && ahb_to == 0 && dma_to2 == 0 && dma_to3 == 0, {dr_chains[15:0], cam_chains[15:0], ah_xfers[15:0]});
            tb_p10_ddr.ckx(`C_L_VFB_BOUND, h_max[0] <= 192 && h_cnt[0] > 100, {h_max[0][15:0], h_cnt[0][15:0]});
            tb_p10_ddr.ckx(`C_L_CPU_BOUND, h_max[6] < 2048 && h_cnt[6] > 20, {h_max[6][15:0], h_cnt[6][15:0]});
            finish_check(950, 0);
            $display("MEAS G5 model=%0s camera beats=%0d  FIFO max occupancy=%0d beats of 512 (margin %0d)  overflow events=%0d  worst client-3 accept wait=%0d cycles = %0d beats at 1.728 M/s  worst stream gap=%0d cycles",
                     fast ? "fast" : "default", cf_beats_in, cf_max, 512 - cf_max, cf_ovf, cam_wait_max, (cam_wait_max * 1728) / 100000 + 1, h_max[7]);
            hist_report("G5 client-3 stream inter-accept gap", 7);
            hist_report("G5 camera DMA write start->first beat", 4);
            hist_report("G5 VFB display read accept->data", 0);
            hist_report("G5 CPU transfer (UI cycles)", 6);
            hist_report("G5 engine DMA read start->first beat", 2);
            $display("MEAS G5 model=%0s chains: camera=%0d engine_write(16 beats, same client 3)=%0d engine_read=%0d cpu xfers=%0d err=%0d frames ok=%0d bad=%0d", fast ? "fast" : "default", cam_chains, eng_chains, dr_chains, ah_xfers, ahb_err, frames_ok, frames_bad);
            dr_chains = 0; ah_xfers = 0; ahb_err = 0;
        end
    endtask


    // ============================================================================================================================
    // G6 extras: AHB phases of hclk, ignored transfers, timeout / fast-fail / recovery
    // ============================================================================================================================
    // one raw AHB transfer (no data checking): returns the wait count (hclk) and the response
    task automatic ahb_raw(input [31:0] a, input wr, input [2:0] size, input [63:0] wd, input reg_exp, output integer waits, output reg rsp, input integer tmo_h);
        integer n;
        begin
            @(posedge hclk); #1;
            hsel = 1'b1; htrans = 2'b10; haddr = a; hwrite = wr; hsize = size; hburst = 3'b000;
            if (reg_exp) begin if (wr) env.exp_wr(4, a, ahb_beat_data(a, size, wd), ~ahb_be32(a, size)); else env.exp_rd(4, a); end
            @(posedge hclk); #1;
            hsel = 1'b0; htrans = 2'b00; hwrite = 1'b0; hwdata = wd;
            n = 0; @(posedge hclk);
            while (hready !== 1'b1 && n < tmo_h) begin @(posedge hclk); n = n + 1; end
            waits = n; rsp = (hresp === 1'b1);
            #1 hwdata = 64'd0;
        end
    endtask
    // hclk = clk/2 at four phases (the AHB64/CDC testbench of the other engineer does the clock-ratio sweep)
    task g6_phases;
        integer k, j; reg [31:0] dh, dl; reg [63:0] d64;
        begin
            for (k = 0; k < 4; k = k + 1) begin
                tb_p10_ddr.hextra = 2.5;                            // shifts the phase of hclk by 2.5 ns per step
                repeat (6) @(posedge clk);
                for (j = 0; j < 6; j = j + 1) begin
                    dh = 32'hABCD_0000 + k * 16 + j; dl = 32'h1357_0000 + j; d64 = {dh, dl};
                    ahb_wr(area_base(5) + 32'h8000 + (k << 8) + (j << 3), 3'd3, d64);
                    ahb_rd(area_base(5) + 32'h8000 + (k << 8) + (j << 3), 3'd3);
                    dl = 32'hCAFE_0000 + j; d64 = (j & 1) ? {dl, 32'h0} : {32'h0, dl};
                    ahb_wr(area_base(5) + 32'h8100 + (k << 8) + (j << 2), 3'd2, d64);
                    ahb_rd(area_base(5) + 32'h8100 + (k << 8) + (j << 2), 3'd2);
                end
                g1_ahb_pipe(1);
            end
            finish_check(850, 0);
        end
    endtask
    // transfers that must be ignored: IDLE, BUSY, HSEL low; no DDR command, hready high, hresp OKAY
    task g6_ignored;
        integer k;
        begin
            for (k = 0; k < 6; k = k + 1) begin
                @(posedge hclk); #1;
                case (k)
                    0: begin hsel = 1'b1; htrans = 2'b00; haddr = area_base(5) + 32'h40; hwrite = 1'b1; hsize = 3'd3; end      // IDLE
                    1: begin hsel = 1'b1; htrans = 2'b01; haddr = area_base(5) + 32'h40; hwrite = 1'b1; hsize = 3'd3; end      // BUSY
                    2: begin hsel = 1'b0; htrans = 2'b10; haddr = area_base(5) + 32'h40; hwrite = 1'b1; hsize = 3'd3; end      // not selected
                    3: begin hsel = 1'b0; htrans = 2'b11; haddr = area_base(5) + 32'h40; hwrite = 1'b0; hsize = 3'd3; end
                    4: begin hsel = 1'b1; htrans = 2'b00; haddr = 32'hFFFF_FFFF; hwrite = 1'b0; hsize = 3'd0; end             // IDLE with an illegal-looking address phase
                    default: begin hsel = 1'b1; htrans = 2'b01; haddr = 32'h0000_0003; hwrite = 1'b1; hsize = 3'd1; end
                endcase
                hwdata = 64'hDEAD_BEEF_DEAD_BEEF;
                repeat (4) begin
                    @(posedge hclk);
                    tb_p10_ddr.ckx(`C_A_RESP, hready === 1'b1 && hresp === 1'b0, {k[15:0], 14'd0, hready, hresp});
                end
                #1 hsel = 1'b0; htrans = 2'b00; hwrite = 1'b0; hwdata = 64'd0;
            end
            finish_check(851, 0);                                  // an unexpected DDR command would have failed attribution
        end
    endtask
    // the DDR stops answering: ERROR after TIMEOUT hclk cycles, fast ERRORs while the late answer is outstanding, recovery afterwards
    task g6_timeout(input integer wr_case);
        integer w1, w2, w3; reg r1, r2, r3; reg [63:0] rd; reg rs;
        begin
            env.u_model.stall_all = 1'b1;
            ahb_raw(area_base(5) + 32'h200, wr_case != 0, 3'd3, 64'h0123_4567_89AB_CDEF, 1'b1, w1, r1, 4000);
            tb_p10_ddr.ckx(`C_A_TIMEOUT, r1 && w1 > 900 && w1 < 1200, {w1[15:0], 15'd0, r1});                        // TIMEOUT parameter: 1024 hclk cycles
            ahb_raw(area_base(5) + 32'h240, 1'b0, 3'd3, 64'd0, 1'b0, w2, r2, 4000);                                 // fails fast while the late response is outstanding
            tb_p10_ddr.ckx(`C_A_TIMEOUT, r2 && w2 < 40, {w2[15:0], 15'd0, r2});
            repeat (200) @(posedge clk);
            env.u_model.stall_all = 1'b0;
            repeat (400) @(posedge clk);
            settle(100);
            env.drop_client(4);                                   // the timed-out access may or may not have reached the DDR (a write may still be performed once)
            ahb_wr(area_base(5) + 32'h280, 3'd3, 64'h0F0E_0D0C_0B0A_0908); ahb_rd(area_base(5) + 32'h280, 3'd3);
            ahb_rd(area_base(5) + 32'h200, 3'd3);
            finish_check(852 + wr_case, 0);
        end
    endtask


    // ============================================================================================================================
    // G9: randomised soak.  Episodes of random length with a random subset of masters (synthetic VFB port, DMA read channel, DMA write
    // channel, CPU window), random model mode / readiness / latency, random short DDR stalls, occasional resets in the middle of traffic.
    // Cross-client RAW is exercised on purpose: the DMA read channel and the CPU read the windows the DMA write channel is writing.
    // Every episode ends with the closure check of every scoreboard (every request answered exactly once).
    // ============================================================================================================================
    reg [31:0] r_sk = 32'h0BAD_CAFE;
    integer    sk_cycles = 0, sk_eps = 0, sk_resets = 0;
    task automatic prime_areas;
        integer a;
        begin
            dma_irq_check = 1'b1;
            ld_pct = 100; st_pct = 100;
            for (a = 0; a < 8; a = a + 1) begin                      // 16 KiB of pseudo random content at the start of every area
                dma_prog(8'd128, area_base(a), 16'd512, 8'h05, 8'hFF);
                dma_run_wr(8'd128, 40000, 1'b0);
            end
            finish_check(980, 0);
        end
    endtask
    task automatic soak_episode(input integer ep, input integer allow_reset);
        integer len, m, pc, pd, l0, l1, sel, k, st_len, w, ra;
        reg vs, dr, dw, ah;
        begin
            r_sk = xs(r_sk); m = (r_sk[10:8] % 5);
            r_sk = xs(r_sk); pc = 40 + (r_sk[15:8] % 217);
            r_sk = xs(r_sk); pd = 40 + (r_sk[15:8] % 217);
            r_sk = xs(r_sk); l0 = 1 + (r_sk[7:0] % 24); l1 = l0 + (r_sk[15:8] % 40);
            r_sk = xs(r_sk); model_cfg(m, pc, pd, l0, l1, r_sk[16]);
            r_sk = xs(r_sk); len = 4000 + (r_sk[23:8] % 12000);
            r_sk = xs(r_sk); sel = r_sk[11:8];
            vs = sel[0] | (sel == 0); dr = sel[1]; dw = sel[2]; ah = sel[3] | (sel == 0);
            r_sk = xs(r_sk); ld_pct = 30 + (r_sk[14:8] % 71); r_sk = xs(r_sk); st_pct = 30 + (r_sk[14:8] % 71);
            // windows: readers inside the primed 16 KiB of areas 1,2,6,7 or (RAW stress) the small window the DMA writer uses in area 4
            r_sk = xs(r_sk); ra = r_sk[9:8];
            dr_lmin = 1; dr_lmax = 1 + (r_sk[15:12] % 16) * 4; dr_nd = 1 + (r_sk[19:16] % 6); dr_wl = 14;
            dw_lmin = 1; dw_lmax = 1 + (r_sk[23:20] % 16) * 2; dw_nd = 1 + (r_sk[27:24] % 6); dw_wl = 12;
            case (ra) 0: dr_lo = area_base(1); 1: dr_lo = area_base(2); 2: dr_lo = area_base(6); default: dr_lo = area_base(7); endcase
            dw_lo = area_base(4);
            if (r_sk[30]) begin dr_lo = area_base(4); dr_wl = 12; end                          // RAW stress: read the window being written
            ah_lo = area_base(5) + 32'h4000 * (ep % 4); ah_wl = 14;                           // CPU writes its own 16 KiB window ...
            ah_rlo = r_sk[29] ? area_base(4) : ah_lo; ah_rwl = r_sk[29] ? 12 : 14;            // ... and reads either that or the DMA-written one
            ah_wr_pct = 30 + (r_sk[7:0] % 50); ah_pipe_pct = r_sk[31] ? 30 : 0; ah_bad_pct = (ep % 3 == 0) ? 5 : 0; ah_gap = r_sk[2:0];
            r_sk = xs(r_sk); dr_gap = r_sk[2:0]; dw_gap = r_sk[5:3];
            dma_cc = 1'b0; dma_irq_check = 1'b0;
            if (vs) vs_on(30 + (r_sk[14:8] % 50), r_sk[17:16] + 1, 5, 55 + r_sk[19:18] * 10, 55 + r_sk[21:20] * 10, 0, 128 << (r_sk[22]));   // isochronous load below the memory capacity: the VFB clients have absolute priority, a saturating VFB starves the CPU by design
            dd_dr = dr; dd_dw = dw; dd_ah = ah;
            if (tb_p10_ddr.verbose > 0) $display("INFO soak ep=%0d cyc=%0d len=%0d mode=%0d pc=%0d pd=%0d lat=%0d..%0d vs=%b dr=%b dw=%b ah=%b ld=%0d st=%0d ah_gap=%0d pipe=%0d bad=%0d", ep, cyc, len, m, pc, pd, l0, l1, vs, dr, dw, ah, ld_pct, st_pct, ah_gap, ah_pipe_pct, ah_bad_pct);
            // optional DDR stall shorter than the DMA / AHB watchdogs
            r_sk = xs(r_sk);
            if (r_sk[13:8] < 12 && m == 0) begin                      // stall_all freezes the reactive skew modes between data and command acceptance: modelling limitation, stalls only in random mode
                repeat (len / 3) @(posedge clk);
                if (tb_p10_ddr.verbose > 0) $display("INFO soak ep=%0d DDR stall of %0d cycles at cyc=%0d", ep, 200 + r_sk[7:0] * 4, cyc);
                env.u_model.stall_all = 1'b1; repeat (200 + r_sk[7:0] * 4) @(posedge clk); env.u_model.stall_all = 1'b0;
                repeat (len / 3) @(posedge clk);
            end else repeat (len) @(posedge clk);
            if (allow_reset && r_sk[20:16] < 6) begin
                sk_resets = sk_resets + 1;
                abort_all = 1'b1; sv_run = 1'b0; sv_left = 0;
                @(posedge clk); #1; obs_en = 1'b0; rst_n = 1'b0; hresetn = 1'b0; arst_n = 1'b0;
                repeat (4 + r_sk[27:24]) @(posedge clk);
                w = 0; while ((dr_busy || dw_busy || ah_busy) && w < 20000) begin @(posedge clk); w = w + 1; end
                #1 rst_n = 1'b1; hresetn = 1'b1;
                repeat (20) @(posedge clk);
                #1 arst_n = 1'b1;
                repeat (10) @(posedge clk);
                dd_dr = 1'b0; dd_dw = 1'b0; dd_ah = 1'b0;
                reset_masters; env.flush_all; abort_all = 1'b0;
                repeat (4) @(posedge clk); obs_en = 1'b1;
                idle_state_check(990, 50);
                model_default;
                prime_areas;
            end else begin
                daemons_off;
                env.u_model.stall_all = 1'b0;
                finish_check(1000 + ep, 0);
            end
            sk_eps = sk_eps + 1; sk_cycles = sk_cycles + len;
        end
    endtask
    task automatic g9_soak(input integer cycles_budget, input [31:0] s);
        integer ep;
        begin
            r_sk = s; ep = 0;
            sk_cycles = 0; sk_eps = 0; sk_resets = 0;
            model_default;
            prime_areas;
            while (sk_cycles < cycles_budget) begin
                soak_episode(ep, (ep % 4) == 3);
                ep = ep + 1;
            end
            $display("INFO soak seed=%h episodes=%0d resets=%0d cycles=%0d tied_read_addresses=%0d", s, sk_eps, sk_resets, sk_cycles, env.ambiguous_reads);
        end
    endtask


    // ============================================================================================================================
    // scenario helpers
    // ============================================================================================================================
    task automatic start_up;
        begin
            do_reset(6, 20);
        end
    endtask
    task automatic wait_sv_done(input integer tmo);
        integer w;
        begin
            w = 0;
            while (!sv_idle(0) && w < tmo) begin @(posedge clk); w = w + 1; end
            if (!sv_idle(0)) tb_p10_ddr.ckx(`C_T_VFB, 1'b0, {sv_ops_acc[15:0], sv_ops_gen[15:0]});
        end
    endtask
    function automatic pending_writes_drained(input allow_aborted_cpu);
        integer cpu_unissued;
        begin
            cpu_unissued = env.qw_wp[4] - env.qw_rp[4];
            pending_writes_drained = (env.pend_writes(0) == 0) ||
                (allow_aborted_cpu && !client_busy[4] && cpu_unissued == 1 &&
                 env.pend_writes(0) == cpu_unissued);
        end
    endfunction

    // The HCLK-only reset aborts at most one CPU transfer. Wait for every
    // accepted native command/data pair and all non-CPU expectations while
    // retaining the canceled CPU expectation until native quiet is observed.
    task automatic settle(input integer n, input allow_aborted_cpu = 1'b0);
        integer w;
        begin
            repeat (8) @(posedge clk);
            w = 0;
            while (!(env.idle_cyc >= n && env.pend_reads(0) == 0 &&
                     pending_writes_drained(allow_aborted_cpu)) && w < 100000) begin
                @(posedge clk); w = w + 1;
            end
            if (w >= 100000) tb_p10_ddr.ckx(`C_T_QUIET, 1'b0, {env.pend_reads(0), env.pend_writes(0)});
            if (allow_aborted_cpu && tb_p10_ddr.verbose > 0)
                $display("ABORT_QUIET waits=%0d busy=%b native_pending=%0d canceled_cpu_expected=%0d",
                         w, client_busy, env.wc_wp - env.wc_rp, env.qw_wp[4] - env.qw_rp[4]);
        end
    endtask
    task automatic finish_check(input integer tag, input integer exp_oob);
        begin
            settle(64);
            env.chk_closed(tag); env.model_check(tag, exp_oob); env.chk_balance(tag);
            tb_p10_ddr.ckx(`C_CL_BUSY, client_busy === 5'd0, {tag[15:0], 11'd0, client_busy});
            tb_p10_ddr.ckx(`C_CL_CREDIT, client_credit === 40'h02_02_20_02_40, {tag[15:0], client_credit});
            inv_flush;
            if (tb_p10_ddr.verbose) $display("INFO checkpoint tag=%0d errors=%0d checks=%0d cyc=%0d", tag, tb_p10_ddr.errors, tb_p10_ddr.checks, cyc);
        end
    endtask

    // ------------------------------------------------------------------ G1 helper: synthetic VFB-port traffic against one model mode
    task automatic vfb_random(input integer nops, input integer wr_pct, input integer skew, input integer mask_sel, input integer cgap, input integer dgap,
                    input integer wlo, input integer wn);
        begin
            sv_wr_pct = wr_pct; sv_skew = skew; sv_mask_sel = mask_sel; sv_cgap = cgap; sv_dgap = dgap; sv_wlo = wlo; sv_wn = wn;
            sv_left = nops; sv_run = 1'b1;
            wait_sv_done(nops * 80 + 10000);
            sv_run = 1'b0;
        end
    endtask
endmodule


// ============================================================================================================================
// p10n_benchB : eits_p10_ddr_arb alone with five behavioural clients (INTERFACE.md 4.5 client protocol).  This is the interface the engine
// glue (T-05) will drive: requests of 1..255 beats with a tag, write data (byte enable, 1 = write) before / with / after the request,
// read data with tag and last, one completion pulse per request.  The env (native model + observer + shadow) is a second instance.
// ============================================================================================================================
module p10n_benchB (
    input wire clk
);
    reg rst_n = 1'b0, arst_n = 1'b0, obs_en = 1'b0;
    reg [7:0] binj = 8'd0;                                       // client-side fault injection: 1 rsp_tag, 2 rdata_tag, 3 rdata_last, 4 lost completion (client 3)
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    function [31:0] xs(input [31:0] s);
        reg [31:0] t;
        begin t = s ^ (s << 13); t = t ^ (t >> 17); t = t ^ (t << 5); xs = t; end
    endfunction
    // ---------------- DUT
    reg  [4:0]    req_valid = 5'd0, req_write = 5'd0;
    wire [4:0]    req_ready;
    reg  [31:0]   ra [0:4];
    reg  [7:0]    rb [0:4];
    reg  [7:0]    rt [0:4];
    wire [159:0]  req_addr = {ra[4], ra[3], ra[2], ra[1], ra[0]};
    wire [39:0]   req_beats = {rb[4], rb[3], rb[2], rb[1], rb[0]};
    wire [39:0]   req_tag = {rt[4], rt[3], rt[2], rt[1], rt[0]};
    reg  [4:0]    wdata_valid = 5'd0;
    wire [4:0]    wdata_ready;
    reg  [255:0]  wd [0:4];
    reg  [31:0]   wm [0:4];
    wire [1279:0] wdata = {wd[4], wd[3], wd[2], wd[1], wd[0]};
    wire [159:0]  wmask = {wm[4], wm[3], wm[2], wm[1], wm[0]};
    wire [4:0]    rdata_valid, rdata_last, rsp_done;
    reg  [4:0]    rdata_ready = 5'b11111;
    wire [1279:0] rdata;
    wire [39:0]   rdata_tag, rsp_tag;
    wire [2:0]    mi_cmd;
    wire          mi_cmd_en, mi_cmd_ready, mi_wr_data_rdy, mi_wr_data_en, mi_wr_data_end, mi_rd_data_valid, mi_rd_data_end, mi_burst;
    wire [28:0]   mi_addr;
    wire [255:0]  mi_wr_data, mi_rd_data;
    wire [31:0]   mi_wr_data_mask;
    wire [4:0]    busy, grant;
    wire [39:0]   credits;
    wire [3:0]    err;
    eits_p10_ddr_arb #(.RSP2_AW(5), .RSP4_AW(1), .RQ_AW(6), .STARVE(8'd32), .LOCK_MAX(8'd8), .WST4_DEPTH(1)) arb (
        .clk(clk), .rst_n(rst_n),
        .req_valid(req_valid), .req_ready(req_ready), .req_write(req_write), .req_addr(req_addr), .req_beats(req_beats), .req_tag(req_tag),
        .wdata_valid(wdata_valid), .wdata_ready(wdata_ready), .wdata(wdata), .wmask(wmask),
        .rdata_valid(rdata_valid), .rdata_ready(rdata_ready), .rdata(rdata), .rdata_last(rdata_last), .rdata_tag(rdata_tag),
        .rsp_done(rsp_done), .rsp_tag(rsp_tag),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr), .mi_cmd_ready(mi_cmd_ready), .mi_wr_data_rdy(mi_wr_data_rdy),
        .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en), .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end), .mi_burst(mi_burst),
        .busy(busy), .grant(grant), .credits(credits), .err(err));
    p10n_env envb (.grant_sideband(grant),
        .clk(clk), .arst_n(arst_n), .dut_rst_n(rst_n), .obs_en(obs_en),
        .d_cmd(mi_cmd), .d_cmd_en(mi_cmd_en), .d_addr(mi_addr), .d_cmd_ready(mi_cmd_ready),
        .d_wr_data_rdy(mi_wr_data_rdy), .d_wr_data(mi_wr_data), .d_wr_data_en(mi_wr_data_en), .d_wr_data_end(mi_wr_data_end),
        .d_wr_data_mask(mi_wr_data_mask), .d_rd_data(mi_rd_data), .d_rd_data_valid(mi_rd_data_valid), .d_rd_data_end(mi_rd_data_end),
        .d_burst(mi_burst));

    wire [39:0] rsp_tag_x   = (binj == 8'd1) ? (rsp_tag ^ {5{8'h04}}) : rsp_tag;
    wire [39:0] rdata_tag_x = (binj == 8'd2) ? (rdata_tag ^ {5{8'h01}}) : rdata_tag;
    wire [4:0]  rdata_last_x = (binj == 8'd3) ? ~rdata_last : rdata_last;
    wire [4:0]  rsp_done_x  = (binj == 8'd4) ? (rsp_done & ~5'b01000) : rsp_done;
    // ---------------- write data feeders: per client FIFO of (data, byte enable); presented in order with random gaps, independent of the request
    localparam integer WQ = 1024;
    reg  [255:0] wf_d [0:5*WQ-1];
    reg  [31:0]  wf_m [0:5*WQ-1];
    integer      wf_wp [0:4];
    integer      wf_rp [0:4];
    integer      wf_pct [0:4];                          // % cycles a beat is offered
    reg  [31:0]  r_wf = 32'h3C3C_5A5A;
    integer      qi;
    initial for (qi = 0; qi < 5; qi = qi + 1) begin wf_wp[qi] = 0; wf_rp[qi] = 0; wf_pct[qi] = 100; ra[qi] = 0; rb[qi] = 0; rt[qi] = 0; wd[qi] = 0; wm[qi] = 0; end
    integer      fc;
    always @(posedge clk) begin
        if (!rst_n) begin wdata_valid <= 5'd0; end
        else begin
            for (fc = 1; fc <= 4; fc = fc + 1) if (fc != 2) begin
                if (wdata_valid[fc] && wdata_ready[fc]) wf_rp[fc] = wf_rp[fc] + 1;
                if (!(wdata_valid[fc] && !wdata_ready[fc])) begin
                    r_wf = xs(r_wf);
                    if (wf_rp[fc] != wf_wp[fc] && ((wf_pct[fc] >= 100) || ((r_wf[15:8] % 100) < wf_pct[fc]))) begin
                        wdata_valid[fc] <= 1'b1; wd[fc] <= wf_d[fc * WQ + (wf_rp[fc] % WQ)]; wm[fc] <= wf_m[fc * WQ + (wf_rp[fc] % WQ)];
                    end else wdata_valid[fc] <= 1'b0;
                end
            end
        end
    end
    // ---------------- read data sinks and completion monitors
    integer      o_tag  [0:5*64-1];                      // outstanding requests per client: tag, beats, kind
    integer      o_beats[0:5*64-1];
    integer      o_wr   [0:5*64-1];
    integer      o_wp [0:4], o_rp [0:4];
    integer      rd_got [0:4];                           // beats delivered of the head read request
    integer      done_n [0:4];
    integer      lat_t0 [0:5*64-1];
    integer      n_req_acc [0:4];
    initial for (qi = 0; qi < 5; qi = qi + 1) begin o_wp[qi] = 0; o_rp[qi] = 0; rd_got[qi] = 0; done_n[qi] = 0; n_req_acc[qi] = 0; end
    reg  [31:0]  r_rs = 32'h1111_7777;
    integer      rc, hi;
    integer      rd_pct2 = 100, rd_pct4 = 100;
    reg          chk_en = 1'b1;
    integer      hdr_cnt = 0;
    always @(posedge clk) begin
        r_rs = xs(r_rs);
        rdata_ready[2] <= (rd_pct2 >= 100) || ((r_rs[15:8] % 100) < rd_pct2);
        rdata_ready[4] <= (rd_pct4 >= 100) || ((r_rs[23:16] % 100) < rd_pct4);
        rdata_ready[1] <= r_rs[0]; rdata_ready[3] <= r_rs[1];                     // irrelevant for write-only clients
        rdata_ready[0] <= r_rs[2];                                                // client 0 has no rdata_ready: must be ignored
        if (rst_n && chk_en) begin
            for (rc = 0; rc <= 4; rc = rc + 1) begin
                // completion pulses first (a read completes at least one cycle after its last beat was taken)
                if (rsp_done_x[rc]) begin
                    hi = rc * 64 + (o_rp[rc] % 64);
                    if (o_rp[rc] == o_wp[rc]) tb_p10_ddr.ckx(`C_B_DONE, 1'b0, {rc[7:0], 8'd0, rsp_tag_x[8*rc +: 8]});
                    else begin
                        tb_p10_ddr.ckx(`C_B_TAG, rsp_tag_x[8*rc +: 8] === o_tag[hi][7:0], {rc[7:0], 8'd0, rsp_tag_x[8*rc +: 8], o_tag[hi][7:0]});
                        tb_p10_ddr.ckx(`C_B_DONE, o_wr[hi] != 0, {rc[7:0], 8'd1, 16'd0, rd_got[rc][15:0]});       // a read completes after its last beat was taken
                        o_rp[rc] = o_rp[rc] + 1; done_n[rc] = done_n[rc] + 1;
                    end
                end
                // read data (client 0 must be accepted in the cycle valid is high; others honour rdata_ready)
                if (rdata_valid[rc] && (rc == 0 || rdata_ready[rc])) begin
                    env_dlv(rc);
                end
            end
        end
    end
    // delivered read beat: data against the observer's snapshot, tag and last against the request in flight
    task automatic env_dlv(input integer c);
        integer h, k;
        begin
            if (tb_p10_ddr.verbose > 2) $display("DBG %0d B dlv c=%0d d0=%h tag=%0d last=%b", cyc, c, rdata[256 * c +: 32], rdata_tag_x[8 * c +: 8], rdata_last[c]);
            envb.dlv_rd(c, rdata[256 * c +: 256]);
            // the head READ request of this client = oldest outstanding read request not yet fully delivered
            h = c * 64 + (o_rp[c] % 64);
            k = o_rp[c];
            while (k != o_wp[c] && o_wr[c * 64 + (k % 64)]) k = k + 1;
            if (k == o_wp[c]) tb_p10_ddr.ckx(`C_B_TAG, 1'b0, {c[7:0], 8'hEE});
            else begin
                h = c * 64 + (k % 64);
                tb_p10_ddr.ckx(`C_B_TAG, rdata_tag_x[8 * c +: 8] === o_tag[h][7:0], {c[7:0], 8'd2, rdata_tag_x[8 * c +: 8], o_tag[h][7:0]});
                rd_got[c] = rd_got[c] + 1;
                tb_p10_ddr.ckx(`C_B_LAST, rdata_last_x[c] === (rd_got[c] == o_beats[h]), {c[7:0], 8'd3, rd_got[c][15:0]});
                if (rd_got[c] == o_beats[h]) begin rd_got[c] = 0; o_wr[h] = 2; end     // fully delivered: mark (2) so the next read becomes the head
            end
        end
    endtask
    // ---------------- request issue (blocks until the request is accepted); registers the expectations of every beat
    reg  [31:0]  r_bd = 32'h2468_1357;
    task automatic bm_req(input integer c, input wr, input [31:0] byte_addr, input integer beats, input integer tag, input integer mask_sel);
        integer k, ix, w; reg [255:0] d; reg [31:0] m, be; reg [31:0] a;
        begin
            a = {byte_addr[31:5], 5'd0};
            // expectations first (the observer needs them before the commands appear)
            for (k = 0; k < beats; k = k + 1) begin
                if (wr) begin
                    r_bd = xs(r_bd); d = {8{r_bd}} ^ {8{k[31:0]}};
                    r_bd = xs(r_bd);
                    case (mask_sel)
                        0: be = 32'hFFFF_FFFF;
                        1: be = r_bd;
                        2: be = (32'd1 << r_bd[4:0]);
                        3: be = ~(32'd1 << r_bd[4:0]);
                        4: be = 32'd0;
                        default: be = r_bd | 32'h8000_0001;
                    endcase
                    envb.exp_wr(c, a + 32 * k, d, ~be);
                    ix = c * WQ + (wf_wp[c] % WQ);
                    wf_d[ix] = d; wf_m[ix] = be; wf_wp[c] = wf_wp[c] + 1;
                end else envb.exp_rd(c, a + 32 * k);
            end
            ix = c * 64 + (o_wp[c] % 64);
            o_tag[ix] = tag; o_beats[ix] = beats; o_wr[ix] = wr; lat_t0[ix] = cyc; o_wp[c] = o_wp[c] + 1;
            // present, hold until accepted
            if (tb_p10_ddr.verbose > 2 && c == 4) $display("DBG %0d B req c=4 wr=%b addr=%h beats=%0d tag=%0d mask_sel=%0d", cyc, wr, byte_addr, beats, tag, mask_sel);
            @(posedge clk); #1;
            req_valid[c] = 1'b1; req_write[c] = wr; ra[c] = byte_addr; rb[c] = beats[7:0]; rt[c] = tag[7:0];
            w = 0; @(posedge clk);
            while (req_ready[c] !== 1'b1 && w < 200000) begin @(posedge clk); w = w + 1; end
            if (w >= 200000) tb_p10_ddr.ckx(`C_T_QUIET, 1'b0, {c[7:0], 8'hB0});
            #1 req_valid[c] = 1'b0; n_req_acc[c] = n_req_acc[c] + 1;
        end
    endtask
    task automatic bm_wait_idle(input integer tmo);
        integer w, c, pend;
        begin
            w = 0; pend = 1;
            while (pend != 0 && w < tmo) begin
                @(posedge clk); w = w + 1; pend = 0;
                for (c = 0; c <= 4; c = c + 1) if (o_rp[c] != o_wp[c]) pend = 1;
            end
            if (pend) tb_p10_ddr.ckx(`C_T_QUIET, 1'b0, {8'hB1, w[15:0]});
            repeat (40) @(posedge clk);
        end
    endtask
    task automatic bm_check(input integer tag);
        integer c;
        begin
            envb.wait_quiet(64);
            repeat (4) @(posedge clk);
            envb.chk_closed(tag); envb.model_check(tag, 0); envb.chk_balance(tag);
            tb_p10_ddr.ckx(`C_CL_BUSY, busy === 5'd0, {tag[15:0], 11'd0, busy});
            tb_p10_ddr.ckx(`C_CL_CREDIT, credits === 40'h02_02_20_02_40, {tag[15:0], credits});
            tb_p10_ddr.ckx(`C_CL_ERR, err === 4'd0, {tag[15:0], 12'd0, err});
            for (c = 0; c <= 4; c = c + 1) tb_p10_ddr.ckx(`C_B_DONE, o_rp[c] == o_wp[c] && wf_rp[c] == wf_wp[c], {tag[15:0], c[7:0], 8'd0, (o_wp[c] - o_rp[c])});
        end
    endtask
    // always-on: credits within capacity, err clear, busy high while a request is outstanding long enough
    integer inv_nb = 0;
    always @(posedge clk) if (rst_n && obs_en) begin
        inv_nb = inv_nb + 1;
        if ((^credits) !== 1'bx && (credits[7:0] > 8'd64 || credits[15:8] > 8'd2 || credits[23:16] > 8'd32 || credits[31:24] > 8'd2 || credits[39:32] > 8'd2)) tb_p10_ddr.ckf(`C_CL_CREDIT, credits);
        if (err !== 4'd0) tb_p10_ddr.ckf(`C_CL_ERR, err);
        if ((^{req_ready, wdata_ready[4], wdata_ready[3], wdata_ready[1], rdata_valid[4], rdata_valid[2], rdata_valid[0], rsp_done, busy}) === 1'bx) begin tb_p10_ddr.ckf(`C_CL_X, 1); if (tb_p10_ddr.verbose > 1) $display("DBG X: req_ready=%b wdata_ready=%b rdata_valid=%b rdata_last=%b rsp_done=%b busy=%b", req_ready, wdata_ready, rdata_valid, rdata_last, rsp_done, busy); end
    end
    always @(posedge clk) if (rst_n && obs_en && ((rdata_valid[0] && rdata_last[0] === 1'bx) || (rdata_valid[2] && rdata_last[2] === 1'bx) || (rdata_valid[4] && rdata_last[4] === 1'bx))) tb_p10_ddr.ckf(`C_CL_X, 2);
    task automatic bm_flush_bulk;
        begin tb_p10_ddr.bulk(`C_CL_CREDIT, inv_nb); tb_p10_ddr.bulk(`C_CL_ERR, inv_nb); inv_nb = 0; end
    endtask
    task automatic bm_start;
        begin
            @(posedge clk); #1 rst_n = 1'b0; arst_n = 1'b0; obs_en = 1'b0;
            repeat (6) @(posedge clk);
            #1 rst_n = 1'b1; repeat (20) @(posedge clk);
            #1 arst_n = 1'b1; repeat (10) @(posedge clk);
            envb.flush_all; obs_en = 1'b1;
        end
    endtask
    // ---------------- scenarios
    function [31:0] bwin(input integer a);               // byte address inside the translated areas (one 128 KiB window each)
        begin
            case (a)
                0: bwin = 32'h0000_1000;                 // VFB window (clients 0 / 1)
                1: bwin = 32'h1000_0000;
                2: bwin = 32'h1020_0000;
                3: bwin = 32'h1030_0000;
                4: bwin = 32'h1044_0000;
                5: bwin = 32'h2000_0000;
                default: bwin = 32'h3000_0000;
            endcase
        end
    endfunction
    // B1: partial byte-enable writes through every write client, read back through every read client, sizes up to 255 beats
    task automatic b1_partial;
        integer c, r, n, mk; reg [31:0] a; integer sz [0:11];
        begin
            sz[0] = 1; sz[1] = 2; sz[2] = 3; sz[3] = 7; sz[4] = 8; sz[5] = 9; sz[6] = 16; sz[7] = 31; sz[8] = 32; sz[9] = 63; sz[10] = 100; sz[11] = 255;
            for (r = 0; r < 12; r = r + 1) begin
                for (c = 1; c <= 4; c = c + 1) if (c != 2) begin
                    n = sz[(r + c) % 12];
                    a = bwin(c == 1 ? 0 : (c == 3 ? 1 + (r % 3) : 4)) + 32'h2000 * (c - 1) + (r << 9);
                    mk = (r + c) % 6;
                    wf_pct[c] = (r % 3 == 0) ? 100 : (r % 3 == 1) ? 50 : 20;
                    bm_req(c, 1'b1, a, n, 16 + 16 * c + r, mk);
                    // read it back with the three read-capable clients
                    bm_req(0, 1'b0, a, n, 100 + r, 0);
                    bm_req(2, 1'b0, a, n, 130 + r, 0);
                    rd_pct2 = (r % 2) ? 40 : 100; rd_pct4 = (r % 2) ? 100 : 30;
                    bm_req(4, 1'b0, a, n, 170 + r, 0);
                end
                bm_wait_idle(200000);
                bm_check(1100 + r);
            end
            rd_pct2 = 100; rd_pct4 = 100;
        end
    endtask
    // B2: all five clients together, random sizes / kinds, request-to-request overlap (one active + one queued per client)
    reg [31:0] r_b2 = 32'h5BAD_1DEA;
    task automatic b2_mix(input integer nreq);
        integer c;
        begin
            fork
                begin : cl0 integer i; reg [31:0] a; integer n; for (i = 0; i < nreq; i = i + 1) begin r_b2 = xs(r_b2); n = 1 + (r_b2[7:0] % 32); r_b2 = xs(r_b2); a = bwin(0) + ((r_b2[15:8] % 64) << 5); bm_req(0, 1'b0, a, n, 1 + (i % 100), 0); end end
                begin : cl1 integer i; reg [31:0] a; integer n; for (i = 0; i < nreq; i = i + 1) begin r_b2 = xs(r_b2); n = 1 + (r_b2[6:0] % 32); r_b2 = xs(r_b2); a = bwin(0) + ((r_b2[15:8] % 64) << 5); bm_req(1, 1'b1, a, n, 1 + (i % 100), 0); end end
                begin : cl2 integer i; reg [31:0] a; integer n; for (i = 0; i < nreq; i = i + 1) begin r_b2 = xs(r_b2); n = 1 + (r_b2[3:0] % 16); r_b2 = xs(r_b2); a = bwin(2) + ((r_b2[15:8] % 128) << 5); bm_req(2, 1'b0, a, n, 1 + (i % 100), 0); end end
                begin : cl3 integer i; reg [31:0] a; integer n; for (i = 0; i < nreq; i = i + 1) begin r_b2 = xs(r_b2); n = 1 + (r_b2[3:0] % 16); r_b2 = xs(r_b2); a = bwin(1) + ((r_b2[15:8] % 128) << 5); bm_req(3, 1'b1, a, n, 1 + (i % 100), 5); end end
                begin : cl4 integer i; reg [31:0] a; integer n; reg w; for (i = 0; i < nreq; i = i + 1) begin r_b2 = xs(r_b2); n = 1 + (r_b2[1:0] % 3); w = r_b2[9]; r_b2 = xs(r_b2); a = bwin(4) + ((r_b2[15:8] % 128) << 5); bm_req(4, w, a, n, 1 + (i % 100), 1); end end
            join
            bm_wait_idle(400000);
            bm_check(1200);
        end
    endtask
    // measurement: per-client request-to-done (UI cycles) for single-beat requests while the other clients are quiet
    task automatic bm_report;
        begin
            $display("MEAS B requests accepted: c0=%0d c1=%0d c2=%0d c3=%0d c4=%0d  attributed rd c0=%0d c2=%0d c4=%0d wr c1=%0d c3=%0d c4=%0d",
                     n_req_acc[0], n_req_acc[1], n_req_acc[2], n_req_acc[3], n_req_acc[4], envb.cn_cl_rd[0], envb.cn_cl_rd[2], envb.cn_cl_rd[4], envb.cn_cl_wr[1], envb.cn_cl_wr[3], envb.cn_cl_wr[4]);
        end
    endtask
endmodule

// ============================================================================================================================
// tb_p10_ddr : clocks, check accounting, group sequencer
// ============================================================================================================================
module tb_p10_ddr;
    // ------------------------------------------------------------------ plusargs
    integer seed = 1, scale = 1, gm = 32'h7FF;
    integer inj = 0, inj_a = 0, inj_b = 0;
    integer verbose = 0, dbg = 0, soak_cyc = 30000, g8v = -1, dmacc = 0, g2sel = 7, g1sel = 127;
    initial if (!$value$plusargs("G1SEL=%d", g1sel)) g1sel = 127;
    initial if (!$value$plusargs("G2SEL=%d", g2sel)) g2sel = 7;
    initial if (!$value$plusargs("DMACC=%d", dmacc)) dmacc = 0;
    initial if (!$value$plusargs("G8V=%d", g8v)) g8v = -1;
    initial if (!$value$plusargs("SOAK=%d", soak_cyc)) soak_cyc = 30000;
    initial if (!$value$plusargs("DBGA=%d", dbg)) dbg = 0;
    initial if (!$value$plusargs("VERBOSE=%d", verbose)) verbose = 0;
    initial begin
        if (!$value$plusargs("SEED=%d", seed)) seed = 1;
        if (!$value$plusargs("SCALE=%d", scale)) scale = 1;
        if (!$value$plusargs("GM=%h", gm)) gm = 32'h7FF;
        if (!$value$plusargs("INJ=%d", inj)) inj = 0;
        if (!$value$plusargs("INJA=%d", inj_a)) inj_a = 0;
        if (!$value$plusargs("INJB=%d", inj_b)) inj_b = 0;
    end

    // ------------------------------------------------------------------ check accounting
    integer checks = 0, errors = 0, cur_grp = 0;
    integer g_chk [0:15];
    integer g_err [0:15];
    integer c_pass [0:255];
    integer c_fail [0:255];
    integer first_id = 0;
    reg [63:0] first_info = 64'd0;
    time    first_t = 0;
    integer ii;
    initial for (ii = 0; ii < 256; ii = ii + 1) begin c_pass[ii] = 0; c_fail[ii] = 0; if (ii < 16) begin g_chk[ii] = 0; g_err[ii] = 0; end end

    function [8*24-1:0] cname(input integer id);
        begin
            case (id)
                1: cname = "EXPQ_OVF";
                2: cname = "CL_RD_DATA";
                3: cname = "CL_RD_EARLY";
                4: cname = "MI_RD_RET";
                5: cname = "MI_WR_MASK";
                6: cname = "MI_WR_DATA";
                7: cname = "MI_WR_ATTR";
                8: cname = "TB_ALIAS";
                9: cname = "MI_RD_ATTR";
                10: cname = "MI_RD_NOCMD";
                11: cname = "MI_CTRL_X";
                12: cname = "MI_CMD_CODE";
                13: cname = "MI_ADDR_ALIGN";
                14: cname = "MI_ADDR_RANGE";
                15: cname = "MI_BURST";
                16: cname = "MI_END_EQ";
                17: cname = "MI_CMD_HOLD";
                18: cname = "MI_DAT_HOLD";
                19: cname = "MI_IDLE_RESET";
                20: cname = "MI_CLOSE";
                21: cname = "MI_MODEL_CNT";
                22: cname = "MI_SKEW_OVF";
                23: cname = "M_OOB";
                24: cname = "CL_RD_END";
                25: cname = "D_ORDER";
                26: cname = "D_LAST";
                27: cname = "T_DMA_RD";
                28: cname = "D_ERROR";
                29: cname = "D_DONE";
                30: cname = "D_IRQ";
                31: cname = "T_DMA_WR";
                32: cname = "A_RESP";
                33: cname = "A_DATA";
                34: cname = "A_LANE";
                35: cname = "T_AHB";
                36: cname = "A_ERR_PROTO";
                37: cname = "T_QUIET";
                38: cname = "CL_X";
                39: cname = "CL_CREDIT";
                40: cname = "CL_ERR";
                41: cname = "D_STATUS";
                42: cname = "VFB_BADCMD";
                43: cname = "V_PIXELS";
                44: cname = "V_FRAME";
                45: cname = "V_SEQ";
                46: cname = "V_UNEXP";
                47: cname = "V_DROP";
                48: cname = "V_UNDER";
                49: cname = "VM_FLAGS";
                50: cname = "T_VFB";
                51: cname = "V_STALL_RECOV";
                52: cname = "V_RST_RECOV";
                53: cname = "D_TIMEOUT";
                54: cname = "D_CONCUR";
                55: cname = "R_STALE";
                56: cname = "R_QUEUES";
                57: cname = "R_ERR";
                58: cname = "L_PROGRESS";
                59: cname = "L_VFB_BOUND";
                60: cname = "L_CPU_BOUND";
                61: cname = "L_FIFO_MARGIN";
                62: cname = "A_TIMEOUT";
                63: cname = "CL_BUSY";
                64: cname = "B_DONE";
                65: cname = "B_TAG";
                66: cname = "B_LAST";
                67: cname = "T_GLOBAL";
                default: cname = "UNKNOWN";
            endcase
        end
    endfunction


    task automatic note_fail(input integer id, input [63:0] info);
        begin
            errors = errors + 1; g_err[cur_grp] = g_err[cur_grp] + 1; c_fail[id] = c_fail[id] + 1;
            if (first_id == 0) begin first_id = id; first_info = info; first_t = $time; end
            if (c_fail[id] <= 6) $display("TB_P10_DDRNAT: MISMATCH %0s info=%h g=%0d t=%0t", cname(id), info, cur_grp, $time);
        end
    endtask
    task automatic ck(input integer id, input cond);
        begin
            checks = checks + 1; g_chk[cur_grp] = g_chk[cur_grp] + 1; c_pass[id] = c_pass[id] + 1;
            if (!cond) note_fail(id, 64'd0);
        end
    endtask
    task automatic ckx(input integer id, input cond, input [63:0] info);
        begin
            checks = checks + 1; g_chk[cur_grp] = g_chk[cur_grp] + 1; c_pass[id] = c_pass[id] + 1;
            if (!cond) note_fail(id, info);
        end
    endtask
    task automatic ckf(input integer id, input [63:0] info);                        // failure-only (per-cycle invariants; passes are counted in bulk)
        begin note_fail(id, info); end
    endtask
    task automatic bulk(input integer id, input integer n);
        begin checks = checks + n; g_chk[cur_grp] = g_chk[cur_grp] + n; c_pass[id] = c_pass[id] + n; end
    endtask

    // ------------------------------------------------------------------ clocks: dma_clk 100 MHz, ddr_hclk 50 MHz (phase adjustable)
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg hclk = 1'b0;
    real hextra = 0.0;
    always begin
        #10;
        if (hextra > 0.0) begin #(hextra); hextra = 0.0; end
        hclk = ~hclk;
    end

    p10n_benchA ba (.clk(clk), .hclk(hclk));
    p10n_benchB bb (.clk(clk));

    task automatic report;
        integer g, k;
        begin
            for (g = 1; g <= 10; g = g + 1)
                if (g_chk[g] > 0) $display("TB_P10_DDRNAT: group G%0d checks=%0d errors=%0d", g, g_chk[g], g_err[g]);
            for (k = 1; k < 256; k = k + 1)
                if (c_pass[k] > 0 || c_fail[k] > 0) $display("TB_P10_DDRNAT: check %0s evaluated=%0d failed=%0d", cname(k), c_pass[k], c_fail[k]);
            for (k = 1; k < 256; k = k + 1)
                if (c_fail[k] > 0) $display("TB_P10_DDRNAT: failed check %0s count=%0d", cname(k), c_fail[k]);
            $display("INFO wr_attr c1=%0d c3=%0d c4=%0d rd_attr c0=%0d c2=%0d c4=%0d  vfb acc wc=%0d wd=%0d rd=%0d dlv=%0d shadow=%0d cyc=%0d",
                     ba.env.cn_cl_wr[1], ba.env.cn_cl_wr[3], ba.env.cn_cl_wr[4], ba.env.cn_cl_rd[0], ba.env.cn_cl_rd[2], ba.env.cn_cl_rd[4],
                     ba.n_vwc_acc, ba.n_vwd_acc, ba.n_vrd_acc, ba.n_vrd_dlv, ba.env.sh_n, ba.cyc);
            if (errors == 0) $display("TB_P10_DDRNAT: PASS checks=%0d errors=0", checks);
            else $display("TB_P10_DDRNAT: FAIL checks=%0d errors=%0d first=%0s", checks, errors, cname(first_id));
        end
    endtask

    initial begin
        if (inj >= 211 && inj <= 214) bb.binj = inj - 210;
        else if (inj >= 200 && inj < 211) begin bb.envb.inj = inj - 200; bb.envb.inj_a = inj_a; bb.envb.inj_b = inj_b; end
        else if (inj >= 100) begin ba.cinj = inj - 100; ba.cinj_a = inj_a; end
        else begin ba.env.inj = inj; ba.env.inj_a = inj_a; ba.env.inj_b = inj_b; end
        ba.dma_cc = (dmacc != 0);
        if (inj == 109) ba.u_vfb.inj_mask = 1'b1;                 // VFB model hook: every write carries mask byte 0 = masked (V2 monitor flag [3])
        if (inj == 17) fork begin : glitch wait (ba.cyc >= inj_b); ba.rst_n = 1'b0; @(posedge clk); #1 ba.rst_n = 1'b1; end join_none
        #50;
        ba.start_up;
        cur_grp = 1;
        if (gm & 32'h10) begin
            cur_grp = 4;
            ba.g4_roundtrip(6 * scale);
            ba.g4_concurrent(3 * scale);
            ba.g4_irq_flags;
            ba.g4_errors;
            ba.g4_timeout_rd;
            ba.g4_timeout_wr;
            ba.g4_chain_collide(0, 40, 0);
            ba.g4_chain_collide(0, 40, 1);
        end
        if (dbg != 0) begin
            cur_grp = 9;
            ba.dr_lo = ba.area_base(1); ba.dw_lo = ba.area_base(0); ba.ah_lo = ba.area_base(5);
            ba.ld_pct = 70; ba.st_pct = 70; ba.dr_nd = 6; ba.dw_nd = 6; ba.ah_wr_pct = 50; ba.ah_pipe_pct = 20; ba.ah_bad_pct = 5;
            if (dbg & 1) ba.vs_on(50, 1, 5, 10, 10, 0, 128);
            if (dbg & 2) ba.dd_ah = 1'b1;
            if (dbg & 4) ba.dd_dr = 1'b1;
            if (dbg & 8) ba.dd_dw = 1'b1;
            repeat (3000) @(posedge clk);
            if (verbose > 2) $display("DBG status: ld_got=%0d ld_exp=%0d st_got=%0d st_exp=%0d dma_status=%h busy=%b cred=%h ld_valid=%b ld_ready=%b mi: cmd_en=%b wen=%b", ba.ld_got, ba.ld_exp, ba.st_got, ba.st_exp, ba.dma_status, ba.client_busy, ba.client_credit, ba.dma_ld_valid_dut, ba.dma_ld_ready, ba.mi_cmd_en, ba.mi_wr_data_en);
            if (verbose > 2) $display("DBG env: cl_rd2=%0d cl_wr3=%0d cn_rc=%0d cn_rr=%0d pend_reads=%0d qr2=%0d/%0d qd2=%0d/%0d", ba.env.cn_cl_rd[2], ba.env.cn_cl_wr[3], ba.env.cn_rc, ba.env.cn_rr, ba.env.pend_reads(0), ba.env.qr_rp[2], ba.env.qr_wp[2], ba.env.qd_rp[2], ba.env.qd_wp[2]);
            ba.daemons_off;
            ba.finish_check(900 + dbg, 0);
        end
        if (gm & 32'h8) begin
            cur_grp = 3;
            ba.g3_sweep(3, (scale >= 2));
        end
        if (gm & 32'h20) begin
            cur_grp = 5;
            ba.g5_point(3, 0);
            if (scale >= 2) ba.g5_point(3, 1);
        end
        if (gm & 32'h400) begin
            cur_grp = 1;
            bb.bm_start;
            bb.b1_partial;
            bb.b2_mix(40 * scale);
            bb.bm_flush_bulk;
            bb.bm_report;
        end
        if (gm & 32'h40) begin
            cur_grp = 6;
            ba.g6_phases;
            ba.g6_ignored;
            ba.g6_timeout(0);
            ba.g6_timeout(1);
        end
        if (gm & 32'h200) begin
            cur_grp = 9;
            ba.g9_soak(soak_cyc, 32'h1BAD_5EED ^ (seed * 32'h9E37_79B1));
        end
        if (gm & 32'h100) begin
            cur_grp = 8;
            if (g8v >= 0) ba.g8_full(g8v);
            else begin
                ba.g8_full(0); ba.g8_full(1); ba.g8_full(2);
                ba.g8_hreset(0); ba.g8_hreset(1); ba.g8_hreset(2);
                ba.g8_ddr_only;
            end
        end
        if (gm & 32'h80) begin
            cur_grp = 7;
            ba.g7_alias(1 * scale);
            ba.g7_straddle(2 * scale);
            ba.g7_bit31;
            ba.g7_bit30;
        end
        if (gm & 32'h4) begin
            cur_grp = 2;
            if (g2sel & 1) ba.g2_clean(5 * scale);
            if (g2sel & 2) ba.g2_stall(2);
            if (g2sel & 4) ba.g2_reset(2);
        end
        if (gm & 32'h2) begin
            cur_grp = 1;
            if (g1sel & 1)  ba.g1_vfb_modes(150 * scale);
            if (g1sel & 2)  ba.g1_model_corners(200 * scale);
            if (g1sel & 4)  ba.g1_dma_lengths(2 * scale);
            if (g1sel & 8)  ba.g1_ahb_lanes;
            if (g1sel & 16) ba.g1_ahb_errors;
            if (g1sel & 32) ba.g1_ahb_pipe(4 * scale);
            if (g1sel & 64) ba.g1_vfb_badcmd;
        end
        report;
        $finish;
    end
    integer wd_cyc = 40000000;
    initial if (!$value$plusargs("WD=%d", wd_cyc)) wd_cyc = 40000000;
    always @(posedge clk) if (ba.cyc > wd_cyc) begin
        ckx(`C_T_GLOBAL, 1'b0, ba.cyc);
        $display("TB_P10_DDRNAT: watchdog at cycle %0d", ba.cyc);
        report;
        $finish;
    end
endmodule

