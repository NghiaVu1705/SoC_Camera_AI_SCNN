// tb_p10_ddr_replay - independent coarse-lap DDR traffic replay through the P10 DDR arbiter (Verification Plan,
// 'Native UI DDR3 va cau CPU': the measurement that decides whether G2 is feasible on the DDR side).
//
// DUT   eits_p10_ddr_arb (the subsystem exposes only the DMA on clients 2/3; the engine glue of Spec T-05 drives the
//       arbiter clients directly, so the arbiter module is the DUT; parameters as in eits_p10_ddr_subsys: RSP4_AW=1,
//       WST4_DEPTH=1).
// Model Verification/soc_sim/models/ddr3_native_model.v and vfb_behav_model.v, both UNMODIFIED.  The model only decodes
//       6 MiB of word addresses, so a region table in the trace maps the real P10 regions (heap 0x1000_0000, weight
//       stage, records, output ring, camera ring, CPU workspace, VFB) onto that window (p10_replay_ddr_shim input side,
//       function xl(); an address that is in no region is mapped outside the window and counted by the model as
//       n_oob).
// Load  client 2/3  the engine pattern of the trace (ddr_replay_ref.py), per node: records prefetch of the next node,
//                   weight/param/LIF loads, then per command (tile x group) the patch loads, a compute gap and the
//                   result writes.  Open-loop compute: a command computes for gap*ENGDIV UI cycles after its patch is
//                   in the pool and the previous command is done; two source pools (load t may start when every
//                   command before the first command of load t-1 has finished), two output regions (compute c waits
//                   for the stores of command c-2), the next node starts only after all stores of the node are
//                   acknowledged.  Engine ports run at the engine clock (ENGDIV UI cycles per engine cycle): one read
//                   request per RQDIV, one read beat consumed per SINKDIV, one write beat per WRDIV; up to RDOUT reads
//                   and WROUT writes outstanding; client-2 read data goes through a glue FIFO of RDF beats.
//       client 0/1  EITS_VFB_RGB565_TRIPLE_720P driven with real 720p line timing (a frame of 1280x90 pixels to keep
//                   the model address window: line structure, pixel clock and beats/s are the real ones), through a
//                   native-slave to client adapter (one beat per command);
//       client 3    also the camera raw-ring writer (priority over the engine at the merge, 16 pixels per beat, 512
//                   beat FIFO) and client 4 a light CPU read/write stream.
// Checks (named, counted, verdict line last): see CK_* below.  The verdict reflects functional checks only; the
// performance numbers are printed as REPLAY lines.
// Plusargs (the FIRST occurrence of a plusarg wins): +TRACE=file +TRWORDS=n (file length, avoids the readmemh warning)
//           +LAT=n (model read latency, the model floors it at 1)  +VIDEO=pct (0 off, 100 nominal, 150)
//           +PACE=0|1 (compute gaps on/off)  +ENGDIV=n (UI cycles per engine cycle)  +RQDIV +SINKDIV +WRDIV (UI cycles per
//           read request / read beat consumed / write beat)  +RDOUT +WROUT (outstanding)  +RDF (glue FIFO beats)
//           +CPUPER=n (cycles between CPU requests, 0 off)  +PCMD=n +PDATA=n +REFON=0|1 (model ready probabilities / refresh)
//           +TSTART=n (engine start cycle)  +MAXCYC=n  +STALLWD=n (no-progress watchdog)  +VERBOSE=1
// Checks (name = id printed in REPLAY_CHK[...] lines): rd_data rd_tag rd_last rd_unexp rsp_rd rsp_wr v0_data v0_resp v1_resp
//           cpu_data cpu_resp err_flags model_oob model_misal model_badcmd model_counts totals_req totals_beat totals_byte
//           audit watchdog timeout drain model_proto mi_burst xlate vfb_proto trace wrq_ovf mi_stable
// Fault-injection insertion points: modules p10_replay_cshim (client side, DUT reset) and p10_replay_ddr_shim (IP side) are
//           pass-through; compile with -DREPLAY_EXT_SHIM and provide modules of the same names to inject a fault.
`timescale 1ns/1ps

`ifndef REPLAY_EXT_SHIM
// pass-through insertion points for black-box fault injection (replaced by -DREPLAY_EXT_SHIM + own modules)
module p10_replay_cshim (
    input  wire         clk,
    input  wire         tb_rst_n,
    output wire         dut_rst_n,
    input  wire [4:0]    t_req_valid, input wire [4:0] t_req_write, input wire [159:0] t_req_addr,
    input  wire [39:0]   t_req_beats, input wire [39:0] t_req_tag,
    input  wire [4:0]    t_wdata_valid, input wire [1279:0] t_wdata, input wire [159:0] t_wmask,
    input  wire [4:0]    t_rdata_ready,
    output wire [4:0]    d_req_valid, output wire [4:0] d_req_write, output wire [159:0] d_req_addr,
    output wire [39:0]   d_req_beats, output wire [39:0] d_req_tag,
    output wire [4:0]    d_wdata_valid, output wire [1279:0] d_wdata, output wire [159:0] d_wmask,
    output wire [4:0]    d_rdata_ready,
    input  wire [4:0]    d_req_ready, input wire [4:0] d_wdata_ready, input wire [4:0] d_rdata_valid,
    input  wire [1279:0] d_rdata, input wire [4:0] d_rdata_last, input wire [39:0] d_rdata_tag,
    input  wire [4:0]    d_rsp_done, input wire [39:0] d_rsp_tag,
    output wire [4:0]    t_req_ready, output wire [4:0] t_wdata_ready, output wire [4:0] t_rdata_valid,
    output wire [1279:0] t_rdata, output wire [4:0] t_rdata_last, output wire [39:0] t_rdata_tag,
    output wire [4:0]    t_rsp_done, output wire [39:0] t_rsp_tag
);
    assign dut_rst_n = tb_rst_n;
    assign d_req_valid = t_req_valid;   assign d_req_write = t_req_write;   assign d_req_addr = t_req_addr;
    assign d_req_beats = t_req_beats;   assign d_req_tag = t_req_tag;
    assign d_wdata_valid = t_wdata_valid; assign d_wdata = t_wdata; assign d_wmask = t_wmask;
    assign d_rdata_ready = t_rdata_ready;
    assign t_req_ready = d_req_ready;   assign t_wdata_ready = d_wdata_ready; assign t_rdata_valid = d_rdata_valid;
    assign t_rdata = d_rdata;           assign t_rdata_last = d_rdata_last;   assign t_rdata_tag = d_rdata_tag;
    assign t_rsp_done = d_rsp_done;     assign t_rsp_tag = d_rsp_tag;
    wire unused_ok = &{1'b0, clk};
endmodule

module p10_replay_ddr_shim (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [2:0]   d_cmd, input wire d_cmd_en, input wire [28:0] d_addr,
    output wire         d_cmd_ready, output wire d_wr_data_rdy,
    input  wire [255:0] d_wr_data, input wire d_wr_data_en, input wire d_wr_data_end, input wire [31:0] d_wr_data_mask,
    output wire [255:0] d_rd_data, output wire d_rd_data_valid, output wire d_rd_data_end,
    output wire [2:0]   m_cmd, output wire m_cmd_en, output wire [28:0] m_addr,
    input  wire         m_cmd_ready, input wire m_wr_data_rdy,
    output wire [255:0] m_wr_data, output wire m_wr_data_en, output wire m_wr_data_end, output wire [31:0] m_wr_data_mask,
    input  wire [255:0] m_rd_data, input wire m_rd_data_valid, input wire m_rd_data_end,
    input  wire         d_burst, output wire s_burst
);
    assign s_burst = d_burst;
    assign m_cmd = d_cmd; assign m_cmd_en = d_cmd_en; assign m_addr = d_addr;
    assign d_cmd_ready = m_cmd_ready; assign d_wr_data_rdy = m_wr_data_rdy;
    assign m_wr_data = d_wr_data; assign m_wr_data_en = d_wr_data_en; assign m_wr_data_end = d_wr_data_end;
    assign m_wr_data_mask = d_wr_data_mask;
    assign d_rd_data = m_rd_data; assign d_rd_data_valid = m_rd_data_valid; assign d_rd_data_end = m_rd_data_end;
    wire unused_ok = &{1'b0, clk, rst_n};
endmodule
`endif

module tb_p10_ddr_replay;
    localparam integer TRMAX = 2097152;           // trace words
    localparam integer MEMB  = 196608;            // 256-bit beats of the native model (6 MiB)
    localparam [63:0]  MAGIC = 64'h4444525054524331;
    localparam [31:0]  CAM_BASE_BEAT = 32'h0100_0000;   // 0x2000_0000 >> 5
    localparam [31:0]  CPU_BASE_BEAT = 32'h0082_2000;   // 0x1044_0000 >> 5
    localparam integer CPU_BEATS = 128;

    // check ids (named): the failure line prints the name
    localparam integer CK_RD_DATA = 0,  CK_RD_TAG = 1,   CK_RD_LAST = 2,   CK_RD_UNEXP = 3,  CK_RSP_RD = 4,
                       CK_RSP_WR = 5,   CK_V0_DATA = 6,  CK_V0_RESP = 7,   CK_V1_RESP = 8,   CK_CPU_DATA = 9,
                       CK_CPU_RESP = 10, CK_ERR_FLAGS = 11, CK_MODEL_OOB = 12, CK_MODEL_MISAL = 13, CK_MODEL_BADCMD = 14,
                       CK_MODEL_COUNTS = 15, CK_TOT_REQ = 16, CK_TOT_BEAT = 17, CK_TOT_BYTE = 18, CK_AUDIT = 19,
                       CK_WATCHDOG = 20, CK_TIMEOUT = 21, CK_DRAIN = 22, CK_MODEL_PROTO = 23, CK_MI_BURST = 24,
                       CK_XLATE = 25, CK_VFB_PROTO = 26, CK_TRACE = 27, CK_WRQ_OVF = 28, CK_MI_STABLE = 29;
    localparam integer NCK = 30;

    // ------------------------------------------------------------------ configuration
    integer LAT = 16, VIDEO = 100, PACE = 1, ENGDIV = 2, RQDIV = -1, SINKDIV = -1, WRDIV = -1, RDOUT = 32, WROUT = 32,
            RDF = 32, CPUPER = 400, PCMD = -1, PDATA = -1, REFON = -1, TSTART = 30000, MAXCYC = 80000000,
            STALLWD = 100000, VERBOSE = 0;
    reg [8*256-1:0] trace_path;

    // ------------------------------------------------------------------ clocks and reset
    reg clk = 1'b0;
    always #5 clk = ~clk;                        // 100 MHz UI clock (dma_clk)
    reg rst_n = 1'b0;
    reg vclk = 1'b0;
    real vhalf = 6.734;
    reg  cfg_done = 1'b0;
    initial begin : vclk_gen
        wait (cfg_done);
        if (VIDEO != 0) forever begin #(vhalf) vclk = ~vclk; end
    end

    // ------------------------------------------------------------------ helper functions
    function [255:0] gen_data(input [31:0] beat, input [15:0] ver);
        integer i;
        reg [31:0] x;
        reg [255:0] r;
        begin
            for (i = 0; i < 8; i = i + 1) begin
                x = beat * 32'h9E3779B1 + {16'd0, ver} * 32'h85EBCA6B + i * 32'hC2B2AE35 + 32'h27D4EB2F;
                x = x ^ (x >> 15);
                x = x * 32'h2C1B3C6D;
                x = x ^ (x >> 12);
                x = x * 32'h297A2D39;
                x = x ^ (x >> 15);
                r[32*i +: 32] = x;
            end
            gen_data = r;
        end
    endfunction
    function [255:0] bytemask(input [31:0] m);
        integer i;
        reg [255:0] r;
        begin
            for (i = 0; i < 32; i = i + 1) r[8*i +: 8] = {8{m[i]}};
            bytemask = r;
        end
    endfunction
    function [255:0] apply(input [255:0] old, input [255:0] nw, input [31:0] m);
        reg [255:0] bm;
        begin
            bm = bytemask(m);
            apply = (old & ~bm) | (nw & bm);
        end
    endfunction
    function integer popc(input [31:0] m);
        integer i, c;
        begin
            c = 0;
            for (i = 0; i < 32; i = i + 1) c = c + m[i];
            popc = c;
        end
    endfunction

    // ------------------------------------------------------------------ trace and region table
    reg [63:0] tr [0:TRMAX-1];
    integer n_nodes, n_cmds, off_reg, off_nodes, off_cmds, off_rd, off_wr, n_regions, job_gid0, exp_gapsum;
    integer vfb_bytes, cam_frame_beats, cam_frames, heap_used, ring_written;
    integer exp_req [0:7];
    integer exp_beat [0:7];
    integer exp_byte [0:7];
    reg [31:0] rg_rb [0:15];
    reg [31:0] rg_sz [0:15];
    reg [31:0] rg_mb [0:15];
    function [31:0] xl(input [31:0] rbeat);
        integer i;
        reg [31:0] r;
        begin
            r = 32'hFFFF_FFFF;
            for (i = 0; i < n_regions; i = i + 1)
                if (rbeat >= rg_rb[i] && rbeat < rg_rb[i] + rg_sz[i]) r = rg_mb[i] + (rbeat - rg_rb[i]);
            xl = r;
        end
    endfunction

    // ------------------------------------------------------------------ shadow memory (what the memory must hold)
    reg [255:0] sh [0:MEMB-1];

    // ------------------------------------------------------------------ DUT and model wiring
    // TB-side (before the client shim)
    reg  c2_valid = 1'b0;  reg [31:0] c2_addr = 32'd0;  reg [7:0] c2_beats = 8'd1, c2_tag = 8'd0;  reg c2_rdy = 1'b1;
    reg  c3_valid = 1'b0;  reg [31:0] c3_addr = 32'd0;  reg [7:0] c3_beats = 8'd1, c3_tag = 8'd0;
    reg  c3_wv = 1'b0;     reg [255:0] c3_wd = 256'd0;  reg [31:0] c3_wm = 32'd0;
    reg  c4_valid = 1'b0;  reg c4_write = 1'b0;  reg [31:0] c4_addr = 32'd0;  reg [7:0] c4_tag = 8'd0;
    reg  c4_wv = 1'b0;     reg [255:0] c4_wd = 256'd0;  reg [31:0] c4_wm = 32'd0;
    wire        c0_valid, c1_valid, c1_wv;
    wire [31:0] c0_addr, c1_addr, c1_wm;
    wire [255:0] c1_wd;
    reg  [7:0]  c0_tag = 8'd0, c1_tag = 8'd0;
    wire [4:0]   t_req_valid   = {c4_valid, c3_valid, c2_valid, c1_valid, c0_valid};
    wire [4:0]   t_req_write   = {c4_write, 1'b1, 1'b0, 1'b1, 1'b0};
    wire [159:0] t_req_addr    = {c4_addr, c3_addr, c2_addr, c1_addr, c0_addr};
    wire [39:0]  t_req_beats   = {8'd1, c3_beats, c2_beats, 8'd1, 8'd1};
    wire [39:0]  t_req_tag     = {c4_tag, c3_tag, c2_tag, c1_tag, c0_tag};
    wire [4:0]   t_wdata_valid = {c4_wv, c3_wv, 1'b0, c1_wv, 1'b0};
    wire [1279:0] t_wdata      = {c4_wd, c3_wd, 256'd0, c1_wd, 256'd0};
    wire [159:0] t_wmask       = {c4_wm, c3_wm, 32'd0, c1_wm, 32'd0};
    wire [4:0]   t_rdata_ready = {1'b1, 1'b1, c2_rdy, 1'b1, 1'b1};
    wire [4:0]   t_req_ready, t_wdata_ready, t_rdata_valid, t_rdata_last, t_rsp_done;
    wire [1279:0] t_rdata;
    wire [39:0]  t_rdata_tag, t_rsp_tag;
    // DUT side
    wire         dut_rst_n;
    wire [4:0]   d_req_valid, d_req_write, d_wdata_valid, d_rdata_ready, d_req_ready, d_wdata_ready, d_rdata_valid,
                 d_rdata_last, d_rsp_done, busy, grant;
    wire [159:0] d_req_addr, d_wmask;
    wire [39:0]  d_req_beats, d_req_tag, d_rdata_tag, d_rsp_tag, credits;
    wire [1279:0] d_wdata, d_rdata;
    wire [3:0]   err;

    p10_replay_cshim u_cshim (
        .clk(clk), .tb_rst_n(rst_n), .dut_rst_n(dut_rst_n),
        .t_req_valid(t_req_valid), .t_req_write(t_req_write), .t_req_addr(t_req_addr), .t_req_beats(t_req_beats),
        .t_req_tag(t_req_tag), .t_wdata_valid(t_wdata_valid), .t_wdata(t_wdata), .t_wmask(t_wmask),
        .t_rdata_ready(t_rdata_ready),
        .d_req_valid(d_req_valid), .d_req_write(d_req_write), .d_req_addr(d_req_addr), .d_req_beats(d_req_beats),
        .d_req_tag(d_req_tag), .d_wdata_valid(d_wdata_valid), .d_wdata(d_wdata), .d_wmask(d_wmask),
        .d_rdata_ready(d_rdata_ready),
        .d_req_ready(d_req_ready), .d_wdata_ready(d_wdata_ready), .d_rdata_valid(d_rdata_valid), .d_rdata(d_rdata),
        .d_rdata_last(d_rdata_last), .d_rdata_tag(d_rdata_tag), .d_rsp_done(d_rsp_done), .d_rsp_tag(d_rsp_tag),
        .t_req_ready(t_req_ready), .t_wdata_ready(t_wdata_ready), .t_rdata_valid(t_rdata_valid), .t_rdata(t_rdata),
        .t_rdata_last(t_rdata_last), .t_rdata_tag(t_rdata_tag), .t_rsp_done(t_rsp_done), .t_rsp_tag(t_rsp_tag));

    wire [2:0]   mi_cmd;
    wire         mi_cmd_en, mi_cmd_ready, mi_wr_data_rdy, mi_wr_data_en, mi_wr_data_end, mi_rd_data_valid, mi_rd_data_end, mi_burst;
    wire [28:0]  mi_addr;
    wire [255:0] mi_wr_data, mi_rd_data;
    wire [31:0]  mi_wr_data_mask;

    eits_p10_ddr_arb #(.RSP2_AW(5), .RSP4_AW(1), .RQ_AW(6), .STARVE(8'd32), .LOCK_MAX(8'd8), .WST4_DEPTH(1)) u_dut (
        .clk(clk), .rst_n(dut_rst_n),
        .req_valid(d_req_valid), .req_ready(d_req_ready), .req_write(d_req_write), .req_addr(d_req_addr),
        .req_beats(d_req_beats), .req_tag(d_req_tag),
        .wdata_valid(d_wdata_valid), .wdata_ready(d_wdata_ready), .wdata(d_wdata), .wmask(d_wmask),
        .rdata_valid(d_rdata_valid), .rdata_ready(d_rdata_ready), .rdata(d_rdata), .rdata_last(d_rdata_last),
        .rdata_tag(d_rdata_tag), .rsp_done(d_rsp_done), .rsp_tag(d_rsp_tag),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr), .mi_cmd_ready(mi_cmd_ready),
        .mi_wr_data_rdy(mi_wr_data_rdy), .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
        .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end),
        .mi_burst(mi_burst), .busy(busy), .grant(grant), .credits(credits), .err(err));

    // region translation between the DUT and the native model: byte address -> model beat, or outside the window
    wire [31:0] xl_beat = xl({5'd0, mi_addr[28:3]} );
    wire [28:0] sh_addr = (xl_beat == 32'hFFFF_FFFF) ? 29'h1FFF_FFF8 : {xl_beat[25:0], mi_addr[2:0]};
    wire         mi_burst_chk;
    wire [2:0]   m_cmd;
    wire         m_cmd_en, m_cmd_ready, m_wr_data_rdy, m_wr_data_en, m_wr_data_end, m_rd_data_valid, m_rd_data_end;
    wire [28:0]  m_addr;
    wire [255:0] m_wr_data, m_rd_data;
    wire [31:0]  m_wr_data_mask;
    p10_replay_ddr_shim u_dshim (
        .clk(clk), .rst_n(rst_n),
        .d_cmd(mi_cmd), .d_cmd_en(mi_cmd_en), .d_addr(sh_addr), .d_cmd_ready(mi_cmd_ready), .d_wr_data_rdy(mi_wr_data_rdy),
        .d_wr_data(mi_wr_data), .d_wr_data_en(mi_wr_data_en), .d_wr_data_end(mi_wr_data_end), .d_wr_data_mask(mi_wr_data_mask),
        .d_rd_data(mi_rd_data), .d_rd_data_valid(mi_rd_data_valid), .d_rd_data_end(mi_rd_data_end),
        .m_cmd(m_cmd), .m_cmd_en(m_cmd_en), .m_addr(m_addr), .m_cmd_ready(m_cmd_ready), .m_wr_data_rdy(m_wr_data_rdy),
        .m_wr_data(m_wr_data), .m_wr_data_en(m_wr_data_en), .m_wr_data_end(m_wr_data_end), .m_wr_data_mask(m_wr_data_mask),
        .m_rd_data(m_rd_data), .m_rd_data_valid(m_rd_data_valid), .m_rd_data_end(m_rd_data_end),
        .d_burst(mi_burst), .s_burst(mi_burst_chk));

    ddr3_native_model #(.SEED(32'h1BAD_B002), .P_CMD(200), .P_DATA(200), .LAT_MIN(16), .LAT_MAX(16), .REF_PERIOD(780),
                        .REF_LEN(26), .MEM_BEATS(MEMB)) u_ddr (
        .clk(clk), .rst_n(rst_n), .cmd(m_cmd), .cmd_en(m_cmd_en), .addr(m_addr), .cmd_ready(m_cmd_ready),
        .wr_data_rdy(m_wr_data_rdy), .wr_data(m_wr_data), .wr_data_en(m_wr_data_en), .wr_data_end(m_wr_data_end),
        .wr_data_mask(m_wr_data_mask), .rd_data(m_rd_data), .rd_data_valid(m_rd_data_valid), .rd_data_end(m_rd_data_end));

    // ------------------------------------------------------------------ video: VFB model with real 720p line timing
    localparam integer VH_ACT = 1280, VH_TOT = 1650, VV_ACT = 90, VV_TOT = 94;      // display
    localparam integer CH_TOT = 3300;                                              // camera line (30 fps at 74.25 MHz)
    reg  vid_on = 1'b0, vid_stop = 1'b0;
    reg  vo_vs_n = 1'b1, vo_de = 1'b0;
    reg  vi_vs_n = 1'b1, vi_de = 1'b0;
    reg  [15:0] vi_data = 16'd0;
    integer vx = 0, vy = 0, cx = 0, cy = 0, cframe = 0;
    wire        vfb_fifo_full, vfb_den, vfb_fifo_empty;
    wire [15:0] vfb_dout;
    wire [2:0]  v_cmd;
    wire        v_cmd_en, v_wen, v_wend;
    wire [28:0] v_addr;
    wire [255:0] v_wd;
    wire [31:0] v_wm;
    wire        v_rdy_cmd = v_cmd[0] ? t_req_ready[0] : t_req_ready[1];
    EITS_VFB_RGB565_TRIPLE_720P #(.IMG_BEATS(7200), .SLOT_STRIDE(65536), .WF_BEATS(256), .RF_BEATS(256), .BURST(32)) u_vfb (
        .I_rst_n(rst_n & vid_on), .I_dma_clk(clk), .I_wr_halt(1'b0), .I_rd_halt(1'b0),
        .I_vin0_clk(vclk), .I_vin0_vs_n(vi_vs_n), .I_vin0_de(vi_de), .I_vin0_data(vi_data), .O_vin0_fifo_full(vfb_fifo_full),
        .I_vout0_clk(vclk), .I_vout0_vs_n(vo_vs_n), .I_vout0_de(vo_de), .O_vout0_den(vfb_den), .O_vout0_data(vfb_dout),
        .O_vout0_fifo_empty(vfb_fifo_empty),
        .I_cmd_ready(v_rdy_cmd), .O_cmd(v_cmd), .O_cmd_en(v_cmd_en), .O_addr(v_addr),
        .I_wr_data_rdy(t_wdata_ready[1]), .O_wr_data_en(v_wen), .O_wr_data_end(v_wend), .O_wr_data(v_wd),
        .O_wr_data_mask(v_wm), .I_rd_data_valid(t_rdata_valid[0]), .I_rd_data_end(t_rdata_valid[0]),
        .I_rd_data(t_rdata[255:0]), .I_init_calib_complete(1'b1));
    assign c0_valid = v_cmd_en && (v_cmd == 3'b001);
    assign c1_valid = v_cmd_en && (v_cmd == 3'b000);
    assign c0_addr  = {1'b0, v_addr, 2'b00};
    assign c1_addr  = {1'b0, v_addr, 2'b00};
    assign c1_wv    = v_wen;
    assign c1_wd    = v_wd;
    assign c1_wm    = ~v_wm;

    // video timing generators (vclk domain) and the camera raw-ring producer (16 pixels per beat, 512 beat FIFO)
    integer cam_prod = 0, cam_cons = 0, cam_over = 0, cam_occ_max = 0, cam_px = 0, cam_bif = 0;
    reg [31:0] cam_abeat [0:1023];
    reg [15:0] cam_ver   [0:1023];
    integer    cam_arr   [0:1023];
    integer    cyc = 0;
    always @(posedge vclk) begin
        if (!(rst_n & vid_on) || vid_stop) begin
            vx <= 0; vy <= 0; cx <= 0; cy <= 0; vo_vs_n <= 1'b1; vo_de <= 1'b0; vi_vs_n <= 1'b1; vi_de <= 1'b0;
            if (!(rst_n & vid_on)) begin cframe <= 0; cam_px <= 0; cam_bif <= 0; end
        end else begin
            vx <= (vx == VH_TOT - 1) ? 0 : vx + 1;
            if (vx == VH_TOT - 1) vy <= (vy == VV_TOT - 1) ? 0 : vy + 1;
            vo_vs_n <= !(vy < 2);
            vo_de   <= (vy >= 4) && (vx < VH_ACT);
            cx <= (cx == CH_TOT - 1) ? 0 : cx + 1;
            if (cx == CH_TOT - 1) cy <= (cy == VV_TOT - 1) ? 0 : cy + 1;
            vi_vs_n <= !(cy < 2);
            vi_de   <= (cy >= 4) && (cx < VH_ACT);
            vi_data <= cx[15:0] ^ {cy[7:0], cframe[7:0]} ^ 16'hA5C3;
            if (cx == CH_TOT - 1 && cy == VV_TOT - 1) begin cframe <= cframe + 1; cam_bif <= 0; end
            if (vi_de) begin
                if (cam_px == 15) begin
                    cam_px <= 0;
                    // beat complete: push into the ring-writer FIFO (512 beats)
                    if (cam_prod - cam_cons >= 512) cam_over <= cam_over + 1;
                    else begin
                        cam_abeat[cam_prod & 1023] <= CAM_BASE_BEAT + (cframe % cam_frames) * cam_frame_beats + cam_bif;
                        cam_ver[cam_prod & 1023]   <= 16'h4000 + cframe[15:0];
                        cam_arr[cam_prod & 1023]   <= cyc;
                        cam_prod <= cam_prod + 1;
                        if (cam_prod + 1 - cam_cons > cam_occ_max) cam_occ_max <= cam_prod + 1 - cam_cons;
                    end
                    cam_bif <= cam_bif + 1;
                end else cam_px <= cam_px + 1;
            end
        end
    end

    // ------------------------------------------------------------------ bookkeeping state of the main process
    integer checks = 0, errors = 0;
    integer ck_fail [0:NCK-1];
    reg [8*16-1:0] ck_name;
    integer ki;

    // engine job
    reg     eng_go, job_done;
    integer node_i, lap_t0, lap_t1;
    integer nd_first, nd_n, nd_pro_f, nd_pro_n, nd_pf_f, nd_pf_n, nd_est, nd_wcls, nd_gid, nd_kind;
    integer nd_t0, nd_ld_stall, nd_st_stall, nd_busy;
    integer nd_start_t [0:127];
    integer nd_end_t   [0:127];
    integer nd_ldst    [0:127];
    integer nd_stst    [0:127];
    integer nd_busyc   [0:127];
    // loader
    integer ld_ph, ld_ptr, ld_end, ld_cmd, ld_sub, ld_cn, ld_cf, ld_np, ld_gate, ld_passed, pro_bound, rq_gate;
    reg     ld_open;
    integer ld_bound [0:127];
    integer rd_seq, rd_issued_beats, rd_issued_reqs;
    // read scoreboard
    reg [31:0] sb_a [0:127];
    reg [31:0] sb_mb [0:127];
    reg [7:0]  sb_n [0:127];
    reg [7:0]  sb_tag [0:127];
    integer sb_wp, sb_rp, sb_dp, sb_beat, rd_ret_beats;
    // sink
    integer sink_cnt, sink_consumed, sink_div_cnt;
    // compute
    integer cp_state, cp_cmd, cp_cnt, cp_done;
    // store
    integer st_cmd, st_sub, st_n, st_f, st_gate, st_pushed, wr_acked_eng, st_ack_cmds, eng_wr_acc;
    reg     st_open;
    integer st_end [0:127];
    reg [31:0] wq_a [0:63];
    reg [4:0]  wq_n [0:63];
    reg [31:0] wq_m [0:63];
    reg [15:0] wq_v [0:63];
    integer wq_wp, wq_rp;
    // client 3 merge / in-flight queue
    reg     c3_active, it_req_done, it_dat_done;
    integer c3_dk, c3_n, c3_src;
    reg [31:0] c3_mb;
    reg [15:0] c3_ver;
    reg [31:0] c3_mask;
    integer c3_seq;
    reg [1:0]  c3q_src [0:127];
    reg [31:0] c3q_mb [0:127];
    reg [7:0]  c3q_n [0:127];
    reg [31:0] c3q_mask [0:127];
    reg [15:0] c3q_ver [0:127];
    reg [7:0]  c3q_tag [0:127];
    integer c3q_wp, c3q_rp, cam_acked, cam_age_max, c3_wait_cur, c3_wait_max, c3_acc_cnt;
    // client 0 / 1 / 4
    reg [255:0] v0q_exp [0:127];
    reg         v0q_chk [0:127];
    integer     v0q_t   [0:127];
    integer v0_wp, v0_rp, v0_dp, v0_reads, v0_lat_max, v0_lat_sum, v0_lat_n, v0_chk_n, v0_seq, v0_wait_cur, v0_wait_max;
    reg [31:0] v1q_mb [0:127];
    integer v1_aw, v1_dw, v1_pair, v1_dp, v1_writes, v1_seq;
    reg [255:0] v1q_d [0:127];
    reg [31:0]  v1q_m [0:127];
    reg [31:0]  v1q_ad [0:127];
    integer v1_wait_cur, v1_wait_max;
    integer cpu_cnt, cpu_state, cpu_t, cpu_seq, cpu_rd, cpu_wr, cpu_dp, cpu_rb, cpu_resp_pending;
    reg [31:0] cpu_mb;
    reg [15:0] cpu_ver;
    reg [31:0] cpu_mask;
    reg        cpu_is_wr;
    reg [255:0] cpu_wdat;
    // statistics
    integer c2_wait_cur, c2_wait_max, c2_wait_tot, c2_cred0, c3_cred0, max_out_rd, min_cr2, min_cr3, c2_valid_cycles;
    integer lap_ready_cycles, lap_acc_rd, lap_acc_wr, lap_cycles_busy;
    integer got_req [0:7];
    integer got_beat [0:7];
    integer got_byte [0:7];
    integer cli_rd_beats, cli_wr_beats;
    integer page_changes, last_page;
    integer progress_t, err_first;
    integer v0_resp_n, v1_resp_n, c4_resp_n;
    reg     rst_seen;
    integer drain_t, audit_bad, audit_first;
    reg     quiesced;
    // temporaries
    reg acc2, acc3r, acc3d, acc4r, acc0, acc1;
    reg [63:0] w64, w64b;
    reg [31:0] tmpa, tmpb;
    integer ti, tj, tk, tn;
    reg [255:0] t256;
    reg nx_c2_valid;
    reg [31:0] nx_c2_addr;
    reg [7:0]  nx_c2_beats, nx_c2_tag;
    reg nx_c3_valid, nx_c3_wv;
    reg [31:0] nx_c3_addr, nx_c3_wm;
    reg [7:0]  nx_c3_beats, nx_c3_tag;
    reg [255:0] nx_c3_wd;
    reg nx_c4_valid, nx_c4_write, nx_c4_wv;
    reg [31:0] nx_c4_addr, nx_c4_wm;
    reg [7:0] nx_c4_tag;
    reg [255:0] nx_c4_wd;
    reg nx_c2_rdy;

    task ckfail(input integer id);
        begin
            ck_fail[id] = ck_fail[id] + 1;
            errors = errors + 1;
            case (id)
                CK_RD_DATA: ck_name = "rd_data"; CK_RD_TAG: ck_name = "rd_tag"; CK_RD_LAST: ck_name = "rd_last";
                CK_RD_UNEXP: ck_name = "rd_unexp"; CK_RSP_RD: ck_name = "rsp_rd"; CK_RSP_WR: ck_name = "rsp_wr";
                CK_V0_DATA: ck_name = "v0_data"; CK_V0_RESP: ck_name = "v0_resp"; CK_V1_RESP: ck_name = "v1_resp";
                CK_CPU_DATA: ck_name = "cpu_data"; CK_CPU_RESP: ck_name = "cpu_resp"; CK_ERR_FLAGS: ck_name = "err_flags";
                CK_MODEL_OOB: ck_name = "model_oob"; CK_MODEL_MISAL: ck_name = "model_misal";
                CK_MODEL_BADCMD: ck_name = "model_badcmd"; CK_MODEL_COUNTS: ck_name = "model_counts";
                CK_TOT_REQ: ck_name = "totals_req"; CK_TOT_BEAT: ck_name = "totals_beat"; CK_TOT_BYTE: ck_name = "totals_byte";
                CK_AUDIT: ck_name = "audit"; CK_WATCHDOG: ck_name = "watchdog"; CK_TIMEOUT: ck_name = "timeout";
                CK_DRAIN: ck_name = "drain"; CK_MODEL_PROTO: ck_name = "model_proto"; CK_MI_BURST: ck_name = "mi_burst";
                CK_XLATE: ck_name = "xlate"; CK_VFB_PROTO: ck_name = "vfb_proto"; CK_TRACE: ck_name = "trace";
                CK_WRQ_OVF: ck_name = "wrq_ovf"; CK_MI_STABLE: ck_name = "mi_stable";
                default: ck_name = "unknown";
            endcase
            if (ck_fail[id] <= 4) $display("REPLAY_CHK[%0s] FAIL cyc=%0d node=%0d", ck_name, cyc, node_i);
        end
    endtask
    task chk(input integer id, input cond);
        begin
            checks = checks + 1;
            if (!cond) ckfail(id);
        end
    endtask

    integer wr_ack_total = 0;
    reg        hc_v = 1'b0, hd_v = 1'b0;
    reg [2:0]  hc_cmd;
    reg [28:0] hc_addr;
    reg [255:0] hd_data;
    reg [31:0] hd_mask;
    // ------------------------------------------------------------------ trace parsing / node control
    task start_node(input integer i);
        reg [63:0] a, b, c, d;
        begin
            a = tr[off_nodes + 4*i]; b = tr[off_nodes + 4*i + 1]; c = tr[off_nodes + 4*i + 2]; d = tr[off_nodes + 4*i + 3];
            nd_first = a[31:0]; nd_n = a[63:32]; nd_pro_f = b[31:0]; nd_pro_n = b[63:32]; nd_pf_f = c[31:0]; nd_pf_n = c[63:32];
            nd_est = d[63:32]; nd_gid = d[31:24]; nd_kind = d[23:16]; nd_wcls = d[15:8];
            nd_start_t[i] = cyc; nd_ld_stall = 0; nd_st_stall = 0; nd_busy = 0;
            ld_ph = 0; ld_ptr = nd_pf_f; ld_end = nd_pf_f + nd_pf_n; ld_cmd = nd_first; ld_passed = nd_first; ld_open = 1'b0;
            ld_sub = 0; ld_cn = 0; ld_cf = 0; ld_np = 0; ld_gate = 0;
            if (VERBOSE) $display("REPLAY_DBG node_start i=%0d gid=%0d cmds=%0d t=%0d", i, nd_gid, nd_n, cyc);
        end
    endtask

    function integer dly(input integer base);       // UI cycles of a configured divider (>= 1)
        begin
            dly = (base < 1) ? 1 : base;
        end
    endfunction

    // read request issue (loads the next-state registers of client 2)
    task issue_rd(input integer idx);
        reg [63:0] w;
        reg [31:0] a, mb;
        integer nb, cls, ub;
        begin
            w = tr[off_rd + idx];
            a = {5'd0, w[26:0]};
            nb = w[31:27]; cls = w[35:32]; ub = w[47:36];
            mb = xl(a);
            chk(CK_XLATE, mb != 32'hFFFF_FFFF);
            nx_c2_valid = 1'b1; nx_c2_addr = {a[26:0], 5'b00000}; nx_c2_beats = nb[7:0]; nx_c2_tag = rd_seq[7:0];
            sb_a[sb_wp & 127] = a; sb_mb[sb_wp & 127] = mb; sb_n[sb_wp & 127] = nb[7:0]; sb_tag[sb_wp & 127] = rd_seq[7:0];
            sb_wp = sb_wp + 1; rd_seq = rd_seq + 1;
            rd_issued_beats = rd_issued_beats + nb; rd_issued_reqs = rd_issued_reqs + 1;
            got_req[cls] = got_req[cls] + 1; got_beat[cls] = got_beat[cls] + nb; got_byte[cls] = got_byte[cls] + ub;
            cli_rd_beats = cli_rd_beats + nb;
            rq_gate = dly(RQDIV);
        end
    endtask

    // ------------------------------------------------------------------ the main process
    always @(posedge clk) begin : main
        cyc = cyc + 1;
        // ---- sample handshakes (values before this edge)
        acc2  = c2_valid && t_req_ready[2];
        acc3r = c3_valid && t_req_ready[3];
        acc3d = c3_wv && t_wdata_ready[3];
        acc4r = c4_valid && t_req_ready[4];
        acc0  = c0_valid && t_req_ready[0];
        acc1  = c1_valid && t_req_ready[1];
        nx_c2_valid = c2_valid && !acc2; nx_c2_addr = c2_addr; nx_c2_beats = c2_beats; nx_c2_tag = c2_tag;
        nx_c3_valid = c3_valid && !acc3r; nx_c3_wv = c3_wv; nx_c3_addr = c3_addr; nx_c3_beats = c3_beats; nx_c3_tag = c3_tag;
        nx_c3_wd = c3_wd; nx_c3_wm = c3_wm;
        nx_c4_valid = c4_valid && !acc4r; nx_c4_write = c4_write; nx_c4_wv = c4_wv; nx_c4_addr = c4_addr; nx_c4_tag = c4_tag;
        nx_c4_wd = c4_wd; nx_c4_wm = c4_wm;
        if (!rst_n) begin
            // reset state of the process
            rst_seen = 1'b0;
        end else begin
            rst_seen = 1'b1;
            // ============================================================ DUT status checks
            if (err !== 4'd0 && err_first < 0) begin
                err_first = cyc;
                chk(CK_ERR_FLAGS, 1'b0);
            end else checks = checks + 1;
            if (mi_cmd_en) chk(CK_MI_BURST, mi_burst_chk === 1'b1);
            // IP-facing handshakes: a command / data beat that was not accepted must be presented unchanged in the next cycle
            if (hc_v) chk(CK_MI_STABLE, m_cmd_en === 1'b1 && m_cmd === hc_cmd && m_addr === hc_addr);
            if (hd_v) chk(CK_MI_STABLE, m_wr_data_en === 1'b1 && m_wr_data === hd_data && m_wr_data_mask === hd_mask);
            hc_v = (m_cmd_en === 1'b1) && (m_cmd_ready !== 1'b1); hc_cmd = m_cmd; hc_addr = m_addr;
            hd_v = (m_wr_data_en === 1'b1) && (m_wr_data_rdy !== 1'b1); hd_data = m_wr_data; hd_mask = m_wr_data_mask;
            if (credits[23:16] < min_cr2) min_cr2 = credits[23:16];
            if (credits[31:24] < min_cr3) min_cr3 = credits[31:24];
            // ============================================================ client 2: data return / completion (scoreboard)
            tk = sb_rp;                                  // pointer before this cycle's data (completion check)
            if (t_rsp_done[2]) begin
                chk(CK_RSP_RD, sb_dp < tk && sb_dp < sb_wp);
                if (sb_dp < sb_wp) begin
                    chk(CK_RSP_RD, t_rsp_tag[23:16] === sb_tag[sb_dp & 127]);
                    sb_dp = sb_dp + 1;
                end
            end
            if (t_rdata_valid[2] && c2_rdy) begin
                if (sb_rp >= sb_wp) chk(CK_RD_UNEXP, 1'b0);
                else begin
                    chk(CK_RD_TAG, t_rdata_tag[23:16] === sb_tag[sb_rp & 127]);
                    chk(CK_RD_LAST, t_rdata_last[2] === (sb_beat == sb_n[sb_rp & 127] - 1));
                    if (sb_mb[sb_rp & 127] != 32'hFFFF_FFFF)
                        chk(CK_RD_DATA, t_rdata[767:512] === sh[sb_mb[sb_rp & 127] + sb_beat]);
                    sb_beat = sb_beat + 1;
                    if (sb_beat == sb_n[sb_rp & 127]) begin sb_beat = 0; sb_rp = sb_rp + 1; end
                end
                rd_ret_beats = rd_ret_beats + 1;
                sink_cnt = sink_cnt + 1;
                progress_t = cyc;
            end
            chk(CK_RD_UNEXP, !(t_rdata_valid[1] || t_rdata_valid[3]));
            // ============================================================ client 3 completions (engine + camera)
            if (t_rsp_done[3] || t_rsp_done[1] || t_rsp_done[4] && cpu_is_wr) begin
                // a write completion is only legal after command AND data were accepted by the IP (model commit)
                wr_ack_total = wr_ack_total + t_rsp_done[3] + t_rsp_done[1] + (t_rsp_done[4] && cpu_is_wr);
                chk(CK_RSP_WR, wr_ack_total <= u_ddr.n_wr_commit);
            end
            if (t_rsp_done[3]) begin
                if (c3q_rp >= c3q_wp) chk(CK_RSP_WR, 1'b0);
                else begin
                    chk(CK_RSP_WR, t_rsp_tag[31:24] === c3q_tag[c3q_rp & 127]);
                    for (tn = 0; tn < c3q_n[c3q_rp & 127]; tn = tn + 1)
                        sh[c3q_mb[c3q_rp & 127] + tn] = apply(sh[c3q_mb[c3q_rp & 127] + tn],
                                                              gen_data(c3q_mb[c3q_rp & 127] + tn, c3q_ver[c3q_rp & 127]),
                                                              c3q_mask[c3q_rp & 127]);
                    if (c3q_src[c3q_rp & 127] == 2'd0) wr_acked_eng = wr_acked_eng + 1; else cam_acked = cam_acked + 1;
                    c3q_rp = c3q_rp + 1;
                    progress_t = cyc;
                end
            end
            // ============================================================ client 0 (VFB display read)
            if (acc0) begin
                tmpb = xl(c0_addr[31:5]);
                v0q_exp[v0_wp & 127] = (tmpb == 32'hFFFF_FFFF) ? 256'd0 : sh[tmpb];
                v0q_chk[v0_wp & 127] = (u_vfb.latest >= 0) && (u_vfb.rslot != u_vfb.wslot) && (tmpb != 32'hFFFF_FFFF);
                v0q_t[v0_wp & 127] = cyc;
                v0_wp = v0_wp + 1; v0_seq = v0_seq + 1; v0_reads = v0_reads + 1; cli_rd_beats = cli_rd_beats + 1;
                v0_wait_cur = 0;
            end else if (c0_valid) begin
                v0_wait_cur = v0_wait_cur + 1;
                if (v0_wait_cur > v0_wait_max) v0_wait_max = v0_wait_cur;
            end
            tk = v0_rp;                                  // pointer before this cycle's data (completion check)
            if (t_rdata_valid[0]) begin
                if (v0_rp >= v0_wp) chk(CK_V0_RESP, 1'b0);
                else begin
                    if (v0q_chk[v0_rp & 127]) begin v0_chk_n = v0_chk_n + 1; chk(CK_V0_DATA, t_rdata[255:0] === v0q_exp[v0_rp & 127]); end
                    tn = cyc - v0q_t[v0_rp & 127];
                    if (tn > v0_lat_max) v0_lat_max = tn;
                    v0_lat_sum = v0_lat_sum + tn; v0_lat_n = v0_lat_n + 1;
                    chk(CK_V0_RESP, t_rdata_last[0] === 1'b1);
                    v0_rp = v0_rp + 1;
                end
            end
            if (t_rsp_done[0]) begin
                chk(CK_V0_RESP, v0_dp < tk);
                chk(CK_V0_RESP, t_rsp_tag[7:0] === v0_dp[7:0]);
                v0_dp = v0_dp + 1; v0_resp_n = v0_resp_n + 1;
            end
            // ============================================================ client 1 (VFB camera write): pair command and data
            if (acc1) begin
                v1q_ad[v1_aw & 127] = c1_addr; v1_aw = v1_aw + 1; v1_seq = v1_seq + 1; v1_writes = v1_writes + 1; v1_wait_cur = 0;
                cli_wr_beats = cli_wr_beats + 1;
            end else if (c1_valid) begin
                v1_wait_cur = v1_wait_cur + 1;
                if (v1_wait_cur > v1_wait_max) v1_wait_max = v1_wait_cur;
            end
            if (c1_wv && t_wdata_ready[1]) begin
                v1q_d[v1_dw & 127] = c1_wd; v1q_m[v1_dw & 127] = c1_wm; v1_dw = v1_dw + 1;
            end
            while (v1_pair < v1_aw && v1_pair < v1_dw) begin
                tmpb = xl(v1q_ad[v1_pair & 127][31:5]);
                chk(CK_XLATE, tmpb != 32'hFFFF_FFFF);
                if (tmpb != 32'hFFFF_FFFF) sh[tmpb] = apply(sh[tmpb], v1q_d[v1_pair & 127], v1q_m[v1_pair & 127]);
                v1_pair = v1_pair + 1;
            end
            if (t_rsp_done[1]) begin
                chk(CK_V1_RESP, v1_dp < v1_aw);
                chk(CK_V1_RESP, t_rsp_tag[15:8] === v1_dp[7:0]);
                v1_dp = v1_dp + 1; v1_resp_n = v1_resp_n + 1;
            end
            // ============================================================ client 4 (CPU light)
            if (t_rdata_valid[4]) begin
                chk(CK_CPU_DATA, t_rdata[1279:1024] === sh[cpu_mb]);
                chk(CK_CPU_RESP, cpu_resp_pending != 0 && !cpu_is_wr);
            end
            if (t_rsp_done[4]) begin
                chk(CK_CPU_RESP, cpu_resp_pending != 0);
                chk(CK_CPU_RESP, t_rsp_tag[39:32] === cpu_tag_exp(cpu_seq));
                if (cpu_is_wr) sh[cpu_mb] = apply(sh[cpu_mb], cpu_wdat, cpu_mask);
                cpu_resp_pending = 0; c4_resp_n = c4_resp_n + 1;
            end
            if (CPUPER > 0 && eng_go && cpu_resp_pending == 0 && !c4_valid && !nx_c4_valid) begin
                if (cpu_t >= CPUPER) begin
                    cpu_t = 0; cpu_cnt = cpu_cnt + 1; cpu_seq = cpu_seq + 1;
                    tmpa = CPU_BASE_BEAT + ((cpu_cnt * 37) % CPU_BEATS);
                    cpu_mb = xl(tmpa);
                    cpu_is_wr = (cpu_cnt % 4) == 3;
                    cpu_ver = 16'h6000 + cpu_cnt[15:0];
                    cpu_mask = 32'hFF << (8 * (cpu_cnt % 4));
                    cpu_wdat = gen_data(cpu_mb, cpu_ver);
                    nx_c4_valid = 1'b1; nx_c4_write = cpu_is_wr; nx_c4_addr = {tmpa[26:0], 5'b0};
                    nx_c4_tag = cpu_tag_exp(cpu_seq);
                    nx_c4_wv = cpu_is_wr; nx_c4_wd = cpu_wdat; nx_c4_wm = cpu_mask;
                    cpu_resp_pending = 1;
                    if (cpu_is_wr) cpu_wr = cpu_wr + 1; else cpu_rd = cpu_rd + 1;
                    if (cpu_is_wr) cli_wr_beats = cli_wr_beats + 1; else cli_rd_beats = cli_rd_beats + 1;
                end else cpu_t = cpu_t + 1;
            end
            if (c4_wv && t_wdata_ready[4]) nx_c4_wv = 1'b0;
            // ============================================================ engine: sink (engine clock)
            sink_div_cnt = sink_div_cnt + 1;
            if (sink_div_cnt >= dly(SINKDIV)) begin
                sink_div_cnt = 0;
                if (sink_cnt > 0) begin sink_cnt = sink_cnt - 1; sink_consumed = sink_consumed + 1; progress_t = cyc; end
            end
            nx_c2_rdy = (sink_cnt < RDF);
            // ============================================================ engine statistics on the request channels
            if (c2_valid && !acc2) begin
                c2_wait_cur = c2_wait_cur + 1; c2_wait_tot = c2_wait_tot + 1;
                if (c2_wait_cur > c2_wait_max) c2_wait_max = c2_wait_cur;
                if (credits[23:16] == 8'd0) c2_cred0 = c2_cred0 + 1;
            end else c2_wait_cur = 0;
            if (c3_valid && !acc3r) begin
                c3_wait_cur = c3_wait_cur + 1;
                if (c3_wait_cur > c3_wait_max) c3_wait_max = c3_wait_cur;
                if (credits[31:24] == 8'd0) c3_cred0 = c3_cred0 + 1;
            end else c3_wait_cur = 0;
            if (sb_wp - sb_dp > max_out_rd) max_out_rd = sb_wp - sb_dp;
            // ============================================================ engine control
            if (!eng_go && cyc >= TSTART) begin
                eng_go = 1'b1; node_i = 0; lap_t0 = cyc;
                start_node(0);
                progress_t = cyc;
            end
            if (eng_go && !job_done) begin
                // ---------------- loader
                if (rq_gate > 0) rq_gate = rq_gate - 1;
                if (ld_ph != 3 && rq_gate == 0 && (!nx_c2_valid) && ((sb_wp - sb_dp) < RDOUT)) begin
                    case (ld_ph)
                        0, 1: begin
                            if (ld_ptr < ld_end) begin issue_rd(ld_ptr); ld_ptr = ld_ptr + 1; progress_t = cyc; end
                            else if (ld_ph == 0) begin ld_ph = 1; ld_ptr = nd_pro_f; ld_end = nd_pro_f + nd_pro_n; end
                            else begin ld_ph = 2; pro_bound = rd_issued_beats; end
                        end
                        default: begin
                            if (ld_cmd >= nd_first + nd_n) ld_ph = 3;
                            else begin
                                w64 = tr[off_cmds + 3*ld_cmd]; w64b = tr[off_cmds + 3*ld_cmd + 2];
                                if (!ld_open) begin
                                    ld_cn = w64[63:32]; ld_cf = w64[31:0]; ld_sub = 0; ld_np = w64b[63:56]; ld_gate = w64b[55:32];
                                end
                                if (ld_cn == 0) begin
                                    ld_bound[ld_cmd & 127] = rd_issued_beats; ld_cmd = ld_cmd + 1; ld_passed = ld_cmd; ld_open = 1'b0;
                                end else if (ld_sub >= ld_np && ld_cn > ld_np && cp_done < ld_gate) begin
                                    // the patch load needs the pool of load t-2 to be free (PARAM_FETCH reads are not gated)
                                end else begin
                                    ld_open = 1'b1;
                                    issue_rd(ld_cf + ld_sub); ld_sub = ld_sub + 1; progress_t = cyc;
                                    if (ld_sub == ld_cn) begin
                                        ld_bound[ld_cmd & 127] = rd_issued_beats; ld_cmd = ld_cmd + 1; ld_passed = ld_cmd; ld_open = 1'b0;
                                    end
                                end
                            end
                        end
                    endcase
                end
                // ---------------- compute (open loop gap)
                if (cp_state == 0) begin
                    if (cp_cmd < nd_first + nd_n) begin
                        if (ld_passed > cp_cmd && sink_consumed >= ld_bound[cp_cmd & 127] &&
                            (cp_cmd == 0 || st_ack_cmds >= cp_cmd - 1)) begin
                            w64b = tr[off_cmds + 3*cp_cmd + 2];
                            cp_cnt = (PACE != 0) ? (w64b[31:0] * ENGDIV) : 1;
                            if (cp_cnt < 1) cp_cnt = 1;
                            cp_state = 1;
                        end else if (ld_passed <= cp_cmd || sink_consumed < ld_bound[cp_cmd & 127]) nd_ld_stall = nd_ld_stall + 1;
                        else nd_st_stall = nd_st_stall + 1;
                    end
                end
                if (cp_state == 1) begin
                    nd_busy = nd_busy + 1;
                    progress_t = cyc;
                    cp_cnt = cp_cnt - 1;
                    if (cp_cnt <= 0) begin cp_state = 0; cp_cmd = cp_cmd + 1; cp_done = cp_done + 1; end
                end
                // ---------------- store (result writes of finished commands into the write queue)
                if (st_gate > 0) st_gate = st_gate - 1;
                if (st_cmd < nd_first + nd_n && cp_done > st_cmd) begin
                    if (!st_open) begin
                        w64 = tr[off_cmds + 3*st_cmd + 1]; st_n = w64[63:32]; st_f = w64[31:0]; st_sub = 0; st_open = 1'b1;
                    end
                    if (st_sub < st_n && st_gate == 0 && (wq_wp - wq_rp) < 64) begin
                        w64 = tr[off_wr + st_f + st_sub];
                        wq_a[wq_wp & 63] = {5'd0, w64[26:0]}; wq_n[wq_wp & 63] = w64[31:27]; wq_m[wq_wp & 63] = w64[63:32];
                        wq_v[wq_wp & 63] = {8'd0, nd_gid[7:0]} + 16'd1;
                        wq_wp = wq_wp + 1; st_sub = st_sub + 1; st_pushed = st_pushed + 1;
                        st_gate = dly(WRDIV) * w64[31:27];
                        progress_t = cyc;
                    end
                    if (st_sub >= st_n) begin
                        st_end[st_cmd & 127] = st_pushed; st_cmd = st_cmd + 1; st_open = 1'b0;
                    end
                end
                while (st_ack_cmds < st_cmd && wr_acked_eng >= st_end[st_ack_cmds & 127]) st_ack_cmds = st_ack_cmds + 1;
                // ---------------- node barrier
                if (cp_done == nd_first + nd_n && st_ack_cmds == nd_first + nd_n && sb_dp == sb_wp && sink_consumed == rd_issued_beats &&
                    ld_ph == 3 && wq_rp == wq_wp) begin
                    nd_end_t[node_i] = cyc; nd_ldst[node_i] = nd_ld_stall; nd_stst[node_i] = nd_st_stall; nd_busyc[node_i] = nd_busy;
                    node_i = node_i + 1;
                    if (node_i >= n_nodes) begin job_done = 1'b1; lap_t1 = cyc; end
                    else start_node(node_i);
                end
            end
            // ============================================================ client 3: merge of camera ring and engine writes
            if (acc3r) begin
                c3q_src[c3q_wp & 127] = c3_src; c3q_mb[c3q_wp & 127] = c3_mb; c3q_n[c3q_wp & 127] = c3_n[7:0];
                c3q_mask[c3q_wp & 127] = c3_mask; c3q_ver[c3q_wp & 127] = c3_ver; c3q_tag[c3q_wp & 127] = c3_tag;
                c3q_wp = c3q_wp + 1; c3_acc_cnt = c3_acc_cnt + 1;
                chk(CK_WRQ_OVF, (c3q_wp - c3q_rp) <= 100);
                it_req_done = 1'b1;
                c3_wait_cur = 0;
            end
            if (acc3d) begin
                if (c3_dk + 1 < c3_n) begin
                    c3_dk = c3_dk + 1;
                    nx_c3_wd = gen_data(c3_mb + c3_dk, c3_ver);
                end else begin it_dat_done = 1'b1; nx_c3_wv = 1'b0; end
            end
            if (c3_active && it_req_done && it_dat_done) c3_active = 1'b0;
            if (!c3_active && !nx_c3_valid) begin
                if (cam_prod > cam_cons) begin
                    tmpa = cam_abeat[cam_cons & 1023];
                    tmpb = xl(tmpa);
                    chk(CK_XLATE, tmpb != 32'hFFFF_FFFF);
                    c3_src = 1; c3_mb = tmpb; c3_n = 1; c3_ver = cam_ver[cam_cons & 1023]; c3_mask = 32'hFFFF_FFFF;
                    tn = cyc - cam_arr[cam_cons & 1023];
                    if (tn > cam_age_max) cam_age_max = tn;
                    cam_cons = cam_cons + 1;
                    nx_c3_valid = 1'b1; nx_c3_addr = {tmpa[26:0], 5'b0}; nx_c3_beats = 8'd1; nx_c3_tag = c3_seq[7:0];
                    c3_active = 1'b1; it_req_done = 1'b0; it_dat_done = 1'b0; c3_dk = 0; c3_seq = c3_seq + 1;
                    nx_c3_wv = 1'b1; nx_c3_wd = gen_data(c3_mb, c3_ver); nx_c3_wm = 32'hFFFF_FFFF;
                    cli_wr_beats = cli_wr_beats + 1;
                end else if (wq_rp < wq_wp && (eng_wr_acc - wr_acked_eng) < WROUT) begin
                    tmpa = wq_a[wq_rp & 63];
                    tmpb = xl(tmpa);
                    chk(CK_XLATE, tmpb != 32'hFFFF_FFFF);
                    c3_src = 0; c3_mb = tmpb; c3_n = wq_n[wq_rp & 63]; c3_ver = wq_v[wq_rp & 63]; c3_mask = wq_m[wq_rp & 63];
                    nx_c3_valid = 1'b1; nx_c3_addr = {tmpa[26:0], 5'b0}; nx_c3_beats = c3_n[7:0]; nx_c3_tag = c3_seq[7:0];
                    c3_active = 1'b1; it_req_done = 1'b0; it_dat_done = 1'b0; c3_dk = 0; c3_seq = c3_seq + 1;
                    nx_c3_wv = 1'b1; nx_c3_wd = gen_data(c3_mb, c3_ver); nx_c3_wm = c3_mask;
                    // class totals of the engine writes (class of the node)
                    got_req[nd_wcls] = got_req[nd_wcls] + 1; got_beat[nd_wcls] = got_beat[nd_wcls] + c3_n;
                    got_byte[nd_wcls] = got_byte[nd_wcls] + popc(c3_mask) * c3_n;
                    cli_wr_beats = cli_wr_beats + c3_n;
                    eng_wr_acc = eng_wr_acc + 1;
                    wq_rp = wq_rp + 1;
                end
            end
            // ============================================================ lap statistics (model side)
            if (eng_go && !job_done) begin
                if (m_cmd_ready) lap_ready_cycles = lap_ready_cycles + 1;
                if (m_cmd_en && m_cmd_ready && m_cmd == 3'b001) lap_acc_rd = lap_acc_rd + 1;
                if (m_cmd_en && m_cmd_ready && m_cmd == 3'b000) lap_acc_wr = lap_acc_wr + 1;
            end
            if (m_cmd_en && m_cmd_ready) begin
                if ((m_addr[28:3] >> 7) != last_page) begin
                    page_changes = page_changes + 1;
                    last_page = m_addr[28:3] >> 7;
                end
            end
            // ============================================================ progress watchdog
            if (eng_go && !job_done && (cyc - progress_t) > STALLWD) begin
                $display("REPLAY_DBG watchdog: node=%0d cp_cmd=%0d cp_state=%0d ld_ph=%0d ld_cmd=%0d sb_wp=%0d sb_rp=%0d sb_dp=%0d sink=%0d st_cmd=%0d wq=%0d/%0d wr_acked=%0d eng_wr_acc=%0d c3q=%0d/%0d c2_valid=%0d c3_valid=%0d",
                         node_i, cp_cmd, cp_state, ld_ph, ld_cmd, sb_wp, sb_rp, sb_dp, sink_cnt, st_cmd, wq_rp, wq_wp, wr_acked_eng,
                         eng_wr_acc, c3q_rp, c3q_wp, c2_valid, c3_valid);
                chk(CK_WATCHDOG, 1'b0);
                finish_run;
            end
            if (cyc > MAXCYC) begin
                chk(CK_TIMEOUT, 1'b0);
                finish_run;
            end
            if (job_done && !quiesced) begin
                // wait for the DUT to drain, then stop the video and let the VFB flush
                if (drain_t == 0 && !vid_stop) vid_stop = 1'b1;
                drain_t = drain_t + 1;
                if (drain_t > 4000 && busy == 5'd0 && !c2_valid && !c3_valid && !c4_valid && !c0_valid && !c1_valid &&
                    cam_prod == cam_cons && c3q_rp == c3q_wp && sb_dp == sb_wp && cpu_resp_pending == 0) quiesced = 1'b1;
                if (drain_t > 400000) begin chk(CK_DRAIN, 1'b0); quiesced = 1'b1; end
            end
            if (quiesced) finish_run;
        end
        // ---- registers towards the DUT side
        c0_tag <= v0_seq[7:0]; c1_tag <= v1_seq[7:0];
        c2_valid <= nx_c2_valid; c2_addr <= nx_c2_addr; c2_beats <= nx_c2_beats; c2_tag <= nx_c2_tag; c2_rdy <= nx_c2_rdy;
        c3_valid <= nx_c3_valid; c3_addr <= nx_c3_addr; c3_beats <= nx_c3_beats; c3_tag <= nx_c3_tag;
        c3_wv <= nx_c3_wv; c3_wd <= nx_c3_wd; c3_wm <= nx_c3_wm;
        c4_valid <= nx_c4_valid; c4_write <= nx_c4_write; c4_addr <= nx_c4_addr; c4_tag <= nx_c4_tag;
        c4_wv <= nx_c4_wv; c4_wd <= nx_c4_wd; c4_wm <= nx_c4_wm;
    end

    function [7:0] cpu_tag_exp(input integer s);
        begin
            cpu_tag_exp = s[7:0];
        end
    endfunction
    // ------------------------------------------------------------------ final checks, report and verdict
    reg finished = 1'b0;
    task finish_run;
        integer b, k, bad;
        integer lap_cyc;
        real ms, cpc, util;
        begin
            if (!finished) begin
                finished = 1'b1;
                // ---- model-side protocol counters
                chk(CK_MODEL_OOB, u_ddr.n_oob == 0);
                chk(CK_MODEL_MISAL, u_ddr.n_misal == 0);
                chk(CK_MODEL_BADCMD, u_ddr.n_bad_cmd == 0);
                chk(CK_MODEL_PROTO, u_ddr.n_wc_over == 0 && u_ddr.n_wd_over == 0 && u_ddr.n_end_bad == 0);
                chk(CK_VFB_PROTO, u_vfb.n_rd_unexp == 0 && u_vfb.n_rf_over == 0 && u_vfb.n_rd_stale == 0);
                if (job_done && quiesced) begin
                    chk(CK_MODEL_COUNTS, u_ddr.n_rd_cmd == cli_rd_beats);
                    chk(CK_MODEL_COUNTS, u_ddr.n_rd_ret == cli_rd_beats);
                    chk(CK_MODEL_COUNTS, u_ddr.n_wr_cmd == cli_wr_beats);
                    chk(CK_MODEL_COUNTS, u_ddr.n_wr_dat == cli_wr_beats);
                    chk(CK_MODEL_COUNTS, u_ddr.n_wr_commit == cli_wr_beats);
                    chk(CK_DRAIN, sb_dp == sb_wp && c3q_rp == c3q_wp && v0_dp == v0_wp && v1_dp == v1_aw && v1_pair == v1_aw &&
                                  v0_rp == v0_wp && cpu_resp_pending == 0);
                    chk(CK_DRAIN, cam_acked == cam_cons && cam_cons == cam_prod);
                    // pattern totals against the trace header
                    for (k = 0; k < 8; k = k + 1) begin
                        chk(CK_TOT_REQ, got_req[k] == exp_req[k]);
                        chk(CK_TOT_BEAT, got_beat[k] == exp_beat[k]);
                        chk(CK_TOT_BYTE, got_byte[k] == exp_byte[k]);
                    end
                    chk(CK_TOT_REQ, node_i == n_nodes);
                    // memory audit: the model memory must equal the shadow everywhere
                    bad = 0;
                    for (b = 0; b < MEMB; b = b + 1)
                        if (u_ddr.mem[b] !== sh[b]) begin
                            bad = bad + 1;
                            if (bad <= 3) $display("REPLAY_DBG audit mismatch beat=%0d got=%h exp=%h", b, u_ddr.mem[b], sh[b]);
                        end
                    audit_bad = bad;
                    checks = checks + 1;
                    if (bad != 0) begin ckfail(CK_AUDIT); end
                end
                // ---- performance report
                lap_cyc = (job_done ? lap_t1 : cyc) - lap_t0;
                ms = lap_cyc / 100000.0;
                cpc = (lap_cyc > 0) ? (lap_acc_rd + lap_acc_wr) * 1.0 / lap_cyc : 0.0;
                util = (lap_ready_cycles > 0) ? (lap_acc_rd + lap_acc_wr) * 1.0 / lap_ready_cycles : 0.0;
                $display("REPLAY_CFG job_gid0=%0d nodes=%0d cmds=%0d lat=%0d video=%0d pace=%0d engdiv=%0d rqdiv=%0d sinkdiv=%0d wrdiv=%0d rdout=%0d wrout=%0d rdf=%0d cpuper=%0d pcmd=%0d pdata=%0d refon=%0d",
                         job_gid0, n_nodes, n_cmds, LAT, VIDEO, PACE, ENGDIV, dly(RQDIV), dly(SINKDIV), dly(WRDIV), RDOUT, WROUT, RDF,
                         CPUPER, u_ddr.p_cmd, u_ddr.p_data, u_ddr.ref_on);
                $display("REPLAY lap_cycles=%0d lap_ms=%0.4f cmds_issued=%0d rd_cmds=%0d wr_cmds=%0d cmds_per_cycle=%0.4f ddr_util=%0.4f ready_cycles=%0d page_changes=%0d",
                         lap_cyc, ms, lap_acc_rd + lap_acc_wr, lap_acc_rd, lap_acc_wr, cpc, util, lap_ready_cycles, page_changes);
                $display("REPLAY_REQ eng_rd_reqs=%0d eng_rd_beats=%0d eng_wr_reqs=%0d all_clients_rd_beats=%0d all_clients_wr_beats=%0d compute_eng_cycles=%0d compute_ui_cycles=%0d",
                         rd_issued_reqs, rd_issued_beats, eng_wr_acc, cli_rd_beats, cli_wr_beats, exp_gapsum, exp_gapsum * ENGDIV);
                $display("REPLAY_ARB c2_wait_cycles=%0d c2_wait_max=%0d c2_credit0_cycles=%0d c3_wait_max=%0d c3_credit0_cycles=%0d max_outstanding_reads=%0d min_credit_c2=%0d min_credit_c3=%0d waited_for_credit=%0s err_first=%0d",
                         c2_wait_tot, c2_wait_max, c2_cred0, c3_wait_max, c3_cred0, max_out_rd, min_cr2, min_cr3,
                         (c2_cred0 + c3_cred0) > 0 ? "yes" : "no", err_first);
                $display("REPLAY_VID v0_reads=%0d v0_lat_max=%0d v0_lat_mean=%0.2f v0_wait_max=%0d v0_checked=%0d v1_writes=%0d v1_wait_max=%0d underruns=%0d drop_full=%0d drop_img=%0d vin_frames=%0d vout_frames=%0d",
                         v0_reads, v0_lat_max, (v0_lat_n > 0) ? v0_lat_sum * 1.0 / v0_lat_n : 0.0, v0_wait_max, v0_chk_n, v1_writes,
                         v1_wait_max, u_vfb.n_underrun, u_vfb.n_drop_full, u_vfb.n_drop_img, u_vfb.vin_frames, u_vfb.vout_frames);
                $display("REPLAY_CAM beats=%0d fifo_max=%0d fifo_depth=512 overflow=%0d age_max=%0d cpu_reads=%0d cpu_writes=%0d",
                         cam_prod, cam_occ_max, cam_over, cam_age_max, cpu_rd, cpu_wr);
                for (k = 0; k < n_nodes && k < 128; k = k + 1)
                    if (nd_end_t[k] > 0)
                        $display("REPLAY_NODE i=%0d elapsed=%0d compute_ui=%0d ld_stall=%0d st_stall=%0d", k, nd_end_t[k] - nd_start_t[k],
                                 nd_busyc[k], nd_ldst[k], nd_stst[k]);
                // ---- verdict
                if (errors == 0) $display("TB_P10_REPLAY: PASS checks=%0d errors=0", checks);
                else begin
                    for (k = 0; k < NCK; k = k + 1) if (ck_fail[k] != 0) $display("REPLAY_FAILED_CHECK id=%0d count=%0d", k, ck_fail[k]);
                    $display("TB_P10_REPLAY: FAIL checks=%0d errors=%0d", checks, errors);
                end
                if (errors != 0) $fatal(1, "TB_P10_REPLAY failed");
                $finish;
            end
        end
    endtask

    // ------------------------------------------------------------------ initialisation
    integer ii, jj, TRWORDS;
    reg [63:0] hw;
    initial begin
        for (ii = 0; ii < NCK; ii = ii + 1) ck_fail[ii] = 0;
        for (ii = 0; ii < 8; ii = ii + 1) begin got_req[ii] = 0; got_beat[ii] = 0; got_byte[ii] = 0; end
        if (!$value$plusargs("TRACE=%s", trace_path)) begin
            $display("TB_P10_REPLAY: FAIL checks=0 errors=1 (no +TRACE)");
            $fatal(1, "no +TRACE");
        end
        if ($value$plusargs("LAT=%d", LAT)) ;
        if ($value$plusargs("VIDEO=%d", VIDEO)) ;
        if ($value$plusargs("PACE=%d", PACE)) ;
        if ($value$plusargs("ENGDIV=%d", ENGDIV)) ;
        if ($value$plusargs("RQDIV=%d", RQDIV)) ;
        if ($value$plusargs("SINKDIV=%d", SINKDIV)) ;
        if ($value$plusargs("WRDIV=%d", WRDIV)) ;
        if ($value$plusargs("RDOUT=%d", RDOUT)) ;
        if ($value$plusargs("WROUT=%d", WROUT)) ;
        if ($value$plusargs("RDF=%d", RDF)) ;
        if ($value$plusargs("CPUPER=%d", CPUPER)) ;
        if ($value$plusargs("PCMD=%d", PCMD)) ;
        if ($value$plusargs("PDATA=%d", PDATA)) ;
        if ($value$plusargs("REFON=%d", REFON)) ;
        if ($value$plusargs("TSTART=%d", TSTART)) ;
        if ($value$plusargs("MAXCYC=%d", MAXCYC)) ;
        if ($value$plusargs("STALLWD=%d", STALLWD)) ;
        if ($value$plusargs("VERBOSE=%d", VERBOSE)) ;
        if (RQDIV < 0) RQDIV = ENGDIV;
        if (SINKDIV < 0) SINKDIV = ENGDIV;
        if (WRDIV < 0) WRDIV = ENGDIV;
        vhalf = 13.468 * 100.0 / ((VIDEO > 0) ? VIDEO : 100) / 2.0;
        if ($value$plusargs("TRWORDS=%d", TRWORDS)) $readmemh(trace_path, tr, 0, TRWORDS - 1);
        else $readmemh(trace_path, tr);                    // (warns 'not enough words' when the file is shorter than TRMAX)
        hw = tr[0];
        if (hw !== MAGIC) begin $display("REPLAY_CHK[trace] FAIL bad magic %h", hw); $display("TB_P10_REPLAY: FAIL checks=1 errors=1"); $fatal(1, "bad trace"); end
        n_nodes = tr[3]; n_cmds = tr[4]; n_regions = tr[7]; off_reg = tr[8]; off_nodes = tr[9]; off_cmds = tr[10];
        off_rd = tr[11]; off_wr = tr[12]; job_gid0 = tr[13]; exp_gapsum = tr[15]; heap_used = tr[16]; ring_written = tr[17];
        vfb_bytes = tr[18]; cam_frame_beats = tr[19] / 32; cam_frames = tr[20];
        for (ii = 0; ii < 8; ii = ii + 1) begin exp_req[ii] = tr[24+3*ii]; exp_beat[ii] = tr[25+3*ii]; exp_byte[ii] = tr[26+3*ii]; end
        for (ii = 0; ii < n_regions; ii = ii + 1) begin
            hw = tr[off_reg + 2*ii]; rg_rb[ii] = hw[31:0]; rg_sz[ii] = hw[63:32]; hw = tr[off_reg + 2*ii + 1]; rg_mb[ii] = hw[31:0];
        end
        // camera / cpu regions must be mapped
        if (xl(CAM_BASE_BEAT) == 32'hFFFF_FFFF || xl(CPU_BASE_BEAT) == 32'hFFFF_FFFF) begin
            $display("REPLAY_CHK[trace] FAIL camera/cpu region missing"); $display("TB_P10_REPLAY: FAIL checks=1 errors=1"); $fatal(1, "regions");
        end
        // all model state starts from the address-derived image
        #1;
        for (ii = 0; ii < MEMB; ii = ii + 1) begin
            t256 = gen_data(ii, 16'd0);
            u_ddr.mem[ii] = t256;
            sh[ii] = t256;
        end
        u_ddr.lat_min = LAT; u_ddr.lat_max = LAT;
        if (PCMD >= 0) u_ddr.p_cmd = PCMD;
        if (PDATA >= 0) u_ddr.p_data = PDATA;
        if (REFON >= 0) u_ddr.ref_on = REFON[0];
        // process state
        cyc = 0; eng_go = 1'b0; job_done = 1'b0; node_i = -1; lap_t0 = 0; lap_t1 = 0; rq_gate = 0; ld_open = 1'b0; ld_ph = 3;
        pro_bound = 0; rd_seq = 0; rd_issued_beats = 0; rd_issued_reqs = 0; sb_wp = 0; sb_rp = 0; sb_dp = 0; sb_beat = 0; rd_ret_beats = 0;
        sink_cnt = 0; sink_consumed = 0; sink_div_cnt = 0; cp_state = 0; cp_cmd = 0; cp_cnt = 0; cp_done = 0;
        st_cmd = 0; st_sub = 0; st_n = 0; st_f = 0; st_gate = 0; st_open = 1'b0; st_pushed = 0; wr_acked_eng = 0; st_ack_cmds = 0; eng_wr_acc = 0;
        wq_wp = 0; wq_rp = 0; c3_active = 1'b0; it_req_done = 1'b0; it_dat_done = 1'b0; c3_dk = 0; c3_n = 1; c3_src = 0; c3_seq = 0;
        c3q_wp = 0; c3q_rp = 0; cam_acked = 0; cam_age_max = 0; c3_wait_cur = 0; c3_wait_max = 0; c3_acc_cnt = 0;
        v0_wp = 0; v0_rp = 0; v0_dp = 0; v0_reads = 0; v0_lat_max = 0; v0_lat_sum = 0; v0_lat_n = 0; v0_chk_n = 0; v0_seq = 0;
        v0_wait_cur = 0; v0_wait_max = 0; v1_aw = 0; v1_dw = 0; v1_pair = 0; v1_dp = 0; v1_writes = 0; v1_seq = 0; v1_wait_cur = 0; v1_wait_max = 0;
        cpu_cnt = 0; cpu_state = 0; cpu_t = 0; cpu_seq = 0; cpu_rd = 0; cpu_wr = 0; cpu_dp = 0; cpu_rb = 0; cpu_resp_pending = 0; cpu_is_wr = 1'b0;
        cpu_mb = 0; cpu_ver = 0; cpu_mask = 0; cpu_wdat = 0;
        c2_wait_cur = 0; c2_wait_max = 0; c2_wait_tot = 0; c2_cred0 = 0; c3_cred0 = 0; max_out_rd = 0; min_cr2 = 255; min_cr3 = 255;
        lap_ready_cycles = 0; lap_acc_rd = 0; lap_acc_wr = 0; cli_rd_beats = 0; cli_wr_beats = 0; page_changes = 0; last_page = -1; progress_t = 0; err_first = -1;
        v0_resp_n = 0; v1_resp_n = 0; c4_resp_n = 0; drain_t = 0; quiesced = 1'b0; audit_bad = 0;
        for (ii = 0; ii < 128; ii = ii + 1) begin nd_end_t[ii] = 0; nd_start_t[ii] = 0; nd_ldst[ii] = 0; nd_stst[ii] = 0; nd_busyc[ii] = 0; end
        cfg_done = 1'b1;
        // reset sequence: DUT, model and VFB are reset together
        rst_n = 1'b0;
        repeat (40) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;
        @(negedge clk);
        vid_on = (VIDEO != 0);
    end
endmodule
