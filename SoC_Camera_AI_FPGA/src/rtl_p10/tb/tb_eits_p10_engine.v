`timescale 1ns/1ps
// tb_eits_p10_engine - P10 engine top skeleton testbench (RTL Plan P12-01, Verification V0-11 and VI-10).
//
// Self-checking, fixed seed, no host paths: every vector comes from the
// directory given with +VECDIR=<dir> (tools/gen_engine_vectors.py output; a
// missing plusarg or file is a FAIL).  BSRAM must be the vendor prim_sim.v
// (the model needs the top-level GSR instance below).  The final line is
//   TB_P10_ENGINE: PASS checks=N errors=0     or     TB_P10_ENGINE: FAIL ...
// and a FAIL ends with $fatal(1) so the process exit status is non-zero.
//
// Plusargs: +VECDIR=<dir> (required)  +ONLY=<scenario|all> (default all)  +FULL84
//           +STOPFAIL (finish at the first failed check)  +MAXCYC=<n> (cycle limit per reset epoch)
//           +FCASE=<n> (scenario fault: run only case Bn)  +SRCONLY=<n> (scenario faults: only source n)
//
// Scenarios (default run = every scenario below except full84):
//   smoke    one node (node 0, STEM, one template command): CSR job, drain data, per-node teardown,
//            source-pool preload count, per-node cycle report (PERF_IDX/PERF_DATA, R-EX-10)
//   fault    injected faults, each followed by CTRL.SOFT_RESET and a clean re-run of the node: DMA read
//            error (0x07), write response error (0x07), hung record fetch -> loader DMA timeout (0x07,
//            below the CSR watchdog even at WATCHDOG=2048), DMA beat/last protocol error (0x07), weight
//            stream hang caught by the CSR watchdog (0x04, source CSR) and by the engine stall watchdog
//            (0x04, source engine), per-node runaway ceiling (0x04), corrupted record section (CRC) and
//            header (0x09), tile controller observation (0x09), drain fault (0x08), invalid FSM state (0x0B)
//   chain    mixed NULL/CONV chain (ADD, STEM, UP2X, DW, MEAN36, MEAN2, LIF, STEM, ADD, DW with stride
//            2x1): node routing, weight reload hand-shake, bank/store re-binding, NULL kernel
//            counters, DW stride flag order at the source hub, per-node cycle report of every node
//   head0    node 0 forced to op HEAD through the record META: head record fields and CRC-32
//   faults   R-EX-09 / CR-P0-11 compensation: every sub-block fault source of the collector is forced
//            while a node is in flight and must stop the job within 8 cycles, latch FAULT_INFO 0x09,
//            raise irq_fault and hold S_ERR until CTRL.SOFT_RESET; the two numeric-domain coherence
//            sources, whose own nets feed back into the child, are also forced at the collector input
//   wb       weight bank load_done error, bank command reply error, output store control reply mismatch
//   idle     a write-response error pulse while idle raises IRQ_STATUS.DMA_ERROR and does not wedge the
//            engine; a sticky sub-block fault that rises while idle faults the next node at its start
//   blind    mem_wr_rsp_done stuck high must not blind the watchdogs
//   stall    handshakes frozen in S_CONV_RUN / S_DRAIN / head write must end in a fault, never a hang
//   head46   the real coarse HEAD node 46 (S32, C=13): head identity, dtype, flags, byte_len, payload, CRC
//   head59   the real helmet HEAD node 59 (model 1, 1 pixel x 3 lanes padded to one beat)
//   longw    the real node 80 (88-row weight load = 4,224 words, longer than the 4,096-cycle CSR
//            watchdog): every accepted weight word is progress, the watchdog must not fire
//   dense    the real DENSE node 2 through the engine
//   spike    the real SPIKE node 10 (packed-S1 source) through the engine
//   drain    pixel/lane varying output store data: raster drain order, BSRAM byte enables
//   headpat  forced-HEAD node 0 with pixel/lane varying data through the head writer
//   midreset CTRL.SOFT_RESET in the middle of a healthy job (weights, run, drain, head write)
//   early    JOB_SUBMIT while the source pools are still being preloaded (power-up and after SOFT_RESET)
//   gate     the sequencer holds back the dispatch (weight reload pending) while the engine waits in S_DISP
//   full84   (+FULL84) the four model jobs of the real program: every node must complete
// WP8: the skeleton node FSM was replaced by eits_p10_node_exec (u_nx).  Every old state probe is
// remapped to the functional equivalent of the new datapath; a scenario whose stimulus was built by
// poking the old FSM is rebuilt through the real interfaces (CSR / record bundle / DDR model /
// forces on the fault-injection nets).  The remap table:
//   u_dut.state_q == ST_IDLE/ST_ERR   -> u_dut.nx_idle / u_dut.node_fault_w
//   u_dut.node_fault_q                -> u_dut.node_fault_w
//   u_dut.op_q / node_q / cmd_q       -> u_dut.u_nx.op_q / node_q / tmpl_q
//   u_dut.os_rsp_{valid,ready,payload}-> u_dut.tw_rsp_{valid,ready,payload} (same store response nets)
//   u_dut.pool_{loaded,mode_load}_r   -> u_sl.sl_init_done + pool_mode_known/lease_active/mode_load_w
//   u_dut.state_q == ST_W{CMD,DATA}   -> u_wl.state_q == S_CMD/S_STREAM (+ n_wait_wload)
//   u_dut.state_q == ST_{RUN,DRAIN,OSC}-> u_nx.act_q&chk_ok_q / u_nx.r_q (R_TWREQ,R_TWWAIT) / oc_q==OC_RSP
//   u_dut.state_q == ST_DISP          -> u_dut.disp_valid && u_dut.nx_idle
//   u_dut.wload_done_r                -> u_dut.wload_done_w (node_exec -> sequencer echo)
//   u_dut.wt_words_w                  -> u_dut.u_wl.words_q
//   u_dut.wb_load_ready (freeze)      -> u_dut.tw_done_valid held (no local timeout -> CSR watchdog)
//   u_dut.os_drain_ready              -> u_dut.tw_drain_ready (same store drain_ready net)
//   u_dut.node_cyc_q (B11)            -> u_dut.node_age_q (top per-node runaway ceiling)
//   u_dut.state_q = 5'd31 (B10)       -> u_dut.u_wl.state_q = 4'hF (illegal encoding -> 0x0B)
// The write master carries two address spaces now: the output ring (HEAD, W1) and the tensor heap
// HEAP_BASE + page*4 KiB (S8 tensors, W0); wr_count is split into wr_ring_count/wr_heap_count.  A
// HEAD node commits one head per (tile, group) command, so the TB drains the ring (T-04 ack model)
// and captures the first committed head for the head-record checks (record v2 layout).  The drained values are compared with the RNE requant of the
// command's bias (weights and sources are zero templates): group 0 uses the record template, group
// g > 0 uses the PARAM_FETCH block, which the DDR model serves as zero because the weight stage at
// 0x1020_0000 lies below the record bundle.  That is a plumbing check of the bias/M/shift/ReLU path,
// NOT a golden match.
module tb_eits_p10_engine;
    localparam integer CLK_NS = 10;
    localparam [31:0] RECORD_BASE = 32'h1028_0000;
    localparam [31:0] OUT_RING_BASE = 32'h1030_0000;
    localparam [31:0] RING_SIZE = 32'h0010_0000;
    localparam [31:0] HEAP_BASE = 32'h1000_0000;      // node_exec HEAP_BASE (tensor-writer destination)
    localparam integer NBEATS = 3460;                // 110720 B / 32
    localparam integer MAX_CYCLES = 600000000;       // default global cycle limit (T x G commands per node now)
    localparam integer NCHAIN = 10;                  // length of the mixed chain (gen_engine_vectors.py CHAIN)
    localparam integer POOL_BEATS = 2048;            // source pool preload: 2 pools x 1024 rows
    localparam integer DMA_TMO = 1024;               // eits_engine_top_full default DMA_TIMEOUT (checked below)
    localparam [31:0] NODE_MAX = 32'h0100_0000;      // top default NODE_MAX_CYCLES (checked below)
    localparam [31:0] ENG_WD  = 32'd6000;            // engine stall watchdog, above the 4096 CSR watchdog
    // long job limits: the WP8 node executor runs the whole T x G command raster of a node (node 0 of
    // the smoke table is 480 tiles), so the per-job limits of the skeleton (one template command) grow.
    localparam integer JOB_LIMIT = 8000000;          // one node / one model job (2-lane FOLD_RQ=1 coarse ~6.5M cycles)

    // node_exec / weight_loader state numbers used by the wait anchors (the top FSM is gone)
    localparam [4:0] NX_R_TWREQ = 5'd9, NX_R_TWWAIT = 5'd10;     // R engine: tensor-writer request / wait
    localparam [1:0] NX_OC_RSP  = 2'd2;                          // store control reply pending
    localparam [3:0] NX_WS_RUN  = 4'd3;                          // weight stream loaded, commands running
    localparam [3:0] WL_S_CMD = 4'd2, WL_S_RSP = 4'd3, WL_S_STREAM = 4'd4, WL_S_LDONE = 4'd5;
    localparam [3:0] WL_S_HALT = 4'd8;                           // weight loader illegal state -> 0x0B

    // vendor primitives (prim_sim.v) refer to GSR.GSRO
    GSR GSR (.GSRI(1'b1));

    reg clk, rst_n;
    initial clk = 1'b0;
    always #(CLK_NS/2) clk = ~clk;

    // ---------------------------------------------------------------- verdict
    integer checks, errors, stopfail, maxcyc, fcase, srconly, nscen;
    task check(input ok, input string msg);
        begin
            checks = checks + 1;
            if (!ok) begin
                errors = errors + 1;
                $display("FAIL: %0s t=%0t", msg, $time);
                if (stopfail != 0) finish_tb;
            end
        end
    endtask
    task finish_tb;
        begin
            if (errors == 0) begin
                $display("TB_P10_ENGINE: PASS checks=%0d errors=0", checks);
                $finish;
            end else begin
                $display("TB_P10_ENGINE: FAIL checks=%0d errors=%0d", checks, errors);
                $fatal(1, "TB_P10_ENGINE: FAIL");
            end
        end
    endtask

    // ---------------------------------------------------------------- vectors
    string vecdir, only;
    reg [255:0] bundle_beats [0:NBEATS-1];
    reg [255:0] head0_beats  [0:NBEATS-1];
    reg [127:0] desc_mem [0:83];
    reg [127:0] param_mem [0:83];
    reg [127:0] desc_one_mem [0:0];
    reg [127:0] chain_desc [0:NCHAIN-1];
    reg [127:0] chain_param [0:NCHAIN-1];
    reg [31:0]  chain_n_mem [0:0];
    reg [31:0]  exp_node_mem [0:83];
    reg [383:0] exp_rq_mem [0:83];
    reg [127:0] exp_head_mem [0:83];
    reg [127:0] n02_desc [0:0];
    reg [127:0] n02_param [0:0];
    reg [127:0] n10_desc [0:0];
    reg [127:0] n10_param [0:0];
    reg [127:0] n46_desc [0:0];
    reg [127:0] n46_param [0:0];
    reg [127:0] n59_desc [0:0];
    reg [127:0] n59_param [0:0];
    reg [127:0] n80_desc [0:0];
    reg [127:0] n80_param [0:0];

    task load_file(input string name, input integer which);
        integer fd;
        string path;
        begin
            path = {vecdir, "/", name};
            fd = $fopen(path, "r");
            if (fd == 0) begin
                $display("FAIL: cannot open vector file %0s", path);
                errors = errors + 1;
                checks = checks + 1;
            end else begin
                $fclose(fd);
                case (which)
                    0:  $readmemh(path, bundle_beats);
                    1:  $readmemh(path, head0_beats);
                    2:  $readmemh(path, desc_mem);
                    3:  $readmemh(path, param_mem);
                    4:  $readmemh(path, desc_one_mem);
                    5:  $readmemh(path, chain_desc);
                    6:  $readmemh(path, chain_param);
                    7:  $readmemh(path, chain_n_mem);
                    8:  $readmemh(path, exp_node_mem);
                    9:  $readmemh(path, exp_rq_mem);
                    10: $readmemh(path, exp_head_mem);
                    11: $readmemh(path, n02_desc);
                    12: $readmemh(path, n02_param);
                    13: $readmemh(path, n10_desc);
                    14: $readmemh(path, n10_param);
                    15: $readmemh(path, n46_desc);
                    16: $readmemh(path, n46_param);
                    17: $readmemh(path, n59_desc);
                    18: $readmemh(path, n59_param);
                    19: $readmemh(path, n80_desc);
                    20: $readmemh(path, n80_param);
                    default: $display("FAIL: load_file selector %0d unknown", which);
                endcase
            end
        end
    endtask

    // ---------------------------------------------------------------- LFSR (fixed seed)
    reg [31:0] lfsr;
    always @(posedge clk) begin
        if (!rst_n) lfsr <= 32'hACE1_2468;
        else        lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
    end

    // ---------------------------------------------------------------- APB
    reg psel, penable, pwrite;
    reg [11:0] paddr;
    reg [31:0] pwdata;
    wire [31:0] prdata;
    wire pready, pslverr;
    task apb_write(input [11:0] a, input [31:0] d);
        begin
            @(posedge clk); #1;
            psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = a; pwdata = d;
            @(posedge clk); #1;
            penable = 1'b1;
            @(posedge clk); #1;
            psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
        end
    endtask
    task apb_read(input [11:0] a, output [31:0] d);
        begin
            @(posedge clk); #1;
            psel = 1'b1; penable = 1'b0; pwrite = 1'b0; paddr = a;
            @(posedge clk); #1;
            penable = 1'b1;
            @(posedge clk);
            d = prdata;
            #1;
            psel = 1'b0; penable = 1'b0;
        end
    endtask

    // ---------------------------------------------------------------- host load
    reg host_valid, host_is_param;
    reg [6:0] host_index;
    reg [127:0] host_wdata;
    wire [83:0] desc_written, param_written;
    wire param_all_valid;
    task host_load(input is_param, input [6:0] idx, input [127:0] data);
        begin
            @(posedge clk); #1;
            host_valid = 1'b1; host_is_param = is_param; host_index = idx; host_wdata = data;
            @(posedge clk); #1;
            host_valid = 1'b0;
        end
    endtask

    // ---------------------------------------------------------------- DDR read model (record bundle)
    reg         rd_active, rd_valid, rd_last, rd_error;
    reg [31:0]  rd_addr;
    reg [15:0]  rd_beats, rd_idx;
    reg [255:0] rd_data;
    reg [3:0]   rd_gap;
    reg         head0_sel;          // serve the bundle whose node-0 META op is HEAD
    reg         rd_err_arm;         // flag one beat of the next burst as DMA error
    reg         rd_hold;            // never answer a request (hung fetch)
    reg         rd_corrupt_arm;     // flip one bit of the first beat of the next burst
    reg         rd_corrupt_section_arm; // B6 targets the first command record even on a cold run
    wire        corrupt_section_now = rd_corrupt_section_arm && (rd_addr == RECORD_BASE + 32'h200);
    reg         rd_proto_arm;       // invert LAST on the first beat of the next request (missing for a single beat, early for a burst)
    integer     rd_req_count;
    wire        mem_rd_req_valid, mem_rd_req_ready, mem_rd_data_ready;
    wire [31:0] mem_rd_req_addr;
    wire [15:0] mem_rd_req_beats;
    wire        mem_rd_data_valid, mem_rd_data_last, mem_rd_data_error;
    wire [255:0] mem_rd_data;
    wire        dp_rst_n = u_dut.dp_rst_n;

    assign mem_rd_req_ready = !rd_active && !rd_valid && !rd_hold;
    assign mem_rd_data_valid = rd_valid;
    assign mem_rd_data = rd_data;
    assign mem_rd_data_last = rd_last;
    assign mem_rd_data_error = rd_error;

    localparam [45:0]   LIF_CH_DEF  = {16'd10, 6'd0, 24'd1};
    localparam [3071:0] LIF_CFG_IMG = {128'd0, {64{LIF_CH_DEF}}};
    reg [255:0] lif_shadow_mem [0:8191];
    function [255:0] beat_at(input [31:0] addr, input [15:0] idx);
        reg [31:0] bi, lc;
        begin
            if ((addr >= 32'h1040_0000) && (addr < 32'h1044_0000)) begin
                bi = ((addr - 32'h1040_0000) >> 5) + {16'd0, idx};
                if (bi < 32'd8192) beat_at = lif_shadow_mem[bi];
                else               beat_at = 256'd0;
            end else if ((addr >= 32'h1026_E140) && (addr < 32'h1026_E2C0)) begin
                lc = ((addr - 32'h1026_E140) >> 5) + {16'd0, idx};
                if (lc < 32'd12) beat_at = LIF_CFG_IMG[lc*256 +: 256];
                else             beat_at = 256'd0;
            end else if (addr < RECORD_BASE) begin
                beat_at = 256'd0;
            end else begin
                bi = ((addr - RECORD_BASE) >> 5) + {16'd0, idx};
                if (bi >= NBEATS)               beat_at = 256'd0;
                else if (head0_sel)             beat_at = head0_beats[bi];
                else                            beat_at = bundle_beats[bi];
            end
        end
    endfunction

    always @(posedge clk) begin
        if (!rst_n) begin
            rd_active <= 1'b0; rd_valid <= 1'b0; rd_last <= 1'b0; rd_error <= 1'b0;
            rd_addr <= 32'd0; rd_beats <= 16'd0; rd_idx <= 16'd0;
            rd_data <= 256'd0; rd_gap <= 4'd0;
        end else begin
            if (mem_rd_req_valid && mem_rd_req_ready) begin
                rd_active <= 1'b1;
                rd_addr <= mem_rd_req_addr;
                rd_beats <= mem_rd_req_beats;
                rd_idx <= 16'd0;
                rd_gap <= {2'b00, lfsr[1:0]};
                rd_req_count <= rd_req_count + 1;
            end else if (rd_active && !rd_valid) begin
                if (rd_gap != 4'd0) begin
                    rd_gap <= rd_gap - 4'd1;
                end else begin
                    rd_valid <= 1'b1;
                    rd_data <= beat_at(rd_addr, rd_idx) ^ (((rd_corrupt_arm || corrupt_section_now) && rd_idx == 16'd0) ? 256'h20 : 256'd0);
                    rd_last <= (rd_idx + 16'd1 == rd_beats) ^ (rd_proto_arm && rd_idx == 16'd0);
                    rd_error <= rd_err_arm;
                    if (rd_err_arm) rd_err_arm <= 1'b0;
                    if (rd_corrupt_arm) rd_corrupt_arm <= 1'b0;
                    if (corrupt_section_now) rd_corrupt_section_arm <= 1'b0;
                    if (rd_proto_arm && rd_idx == 16'd0) rd_proto_arm <= 1'b0;
                end
            end
            if (rd_valid && mem_rd_data_ready) begin
                rd_valid <= 1'b0;
                rd_error <= 1'b0;
                if (rd_idx + 16'd1 == rd_beats) rd_active <= 1'b0;
                else rd_idx <= rd_idx + 16'd1;
            end
        end
    end

    // ---------------------------------------------------------------- DDR write model (output ring)
    wire        mem_wr_valid, mem_wr_ready;
    wire [31:0] mem_wr_addr;
    wire [255:0] mem_wr_data;
    wire        mem_wr_last;
    wire [31:0] mem_wr_mask;
    wire        mem_wr_rsp_done;     // write response model: one done pulse per accepted write
    reg         wr_ready_r;
    reg         wr_rsp_err;          // pulse mem_wr_rsp_error
    reg         rsp_stuck;           // mem_wr_rsp_done stuck high (adapter bug)
    reg [255:0] ring_mem [0:4095];
    // WP8: the tensor writer / head writer now wait for a write acknowledgement (wr_done), so the DDR
    // model must return mem_wr_rsp_done.  The old model tied it to rsp_stuck (0 normally) because the
    // skeleton write path was fire-and-forget.  One done pulse per accepted write, a few cycles later.
    reg  [5:0]  wr_pending;
    reg  [2:0]  wr_lat;
    reg         wr_done_r;
    wire        wr_acc = mem_wr_valid && mem_wr_ready && mem_wr_last;
    assign mem_wr_rsp_done = rsp_stuck | wr_done_r;
    always @(posedge clk) begin
        if (!rst_n) begin
            wr_pending <= 6'd0;
            wr_lat     <= 3'd0;
            wr_done_r  <= 1'b0;
        end else begin
            wr_done_r  <= 1'b0;
            wr_pending <= wr_pending + (wr_acc ? 6'd1 : 6'd0) - (wr_done_r ? 6'd1 : 6'd0);
            if (wr_acc)               wr_lat <= 3'd3;
            else if (wr_lat != 3'd0)  wr_lat <= wr_lat - 3'd1;
            if (wr_lat == 3'd0 && wr_pending != 6'd0 && !wr_done_r) wr_done_r <= 1'b1;
        end
    end
    // WP8: the write master carries two address spaces - the output ring (HEAD records, W1) and the
    // tensor heap HEAP_BASE + page*4 KiB (S8 tensor writes of every conv node, W0).  Old wr_count was
    // the ring-only counter of the skeleton; it is split so the head-record checks stay exact.
    integer     wr_count, wr_bad_addr;      // all writes / writes outside both modelled address spaces
    integer     wr_ring_count, wr_heap_count;
    assign mem_wr_ready = wr_ready_r;
    always @(posedge clk) begin
        if (!rst_n) begin
            wr_ready_r <= 1'b1;
            wr_count <= 0;
            wr_bad_addr <= 0;
            wr_ring_count <= 0;
            wr_heap_count <= 0;
        end else begin
            wr_ready_r <= lfsr[3] | lfsr[5] | lfsr[7];   // random back-pressure, mostly ready
            if (mem_wr_valid && mem_wr_ready) begin
                wr_count <= wr_count + 1;
                if ((mem_wr_addr >= OUT_RING_BASE) && (mem_wr_addr < OUT_RING_BASE + RING_SIZE)) begin
                    wr_ring_count <= wr_ring_count + 1;
                    ring_mem[((mem_wr_addr - OUT_RING_BASE) >> 5) & 32'hFFF] <= mem_wr_data;
                    if (mem_wr_addr[4:0] != 5'd0) wr_bad_addr <= wr_bad_addr + 1;
                end else if ((mem_wr_addr >= HEAP_BASE) && (mem_wr_addr < HEAP_BASE + 32'h0020_0000)) begin
                    wr_heap_count <= wr_heap_count + 1;
                    if (mem_wr_addr[4:0] != 5'd0) wr_bad_addr <= wr_bad_addr + 1;
                end else if ((mem_wr_addr >= 32'h1040_0000) && (mem_wr_addr < 32'h1044_0000)) begin
                    lif_shadow_mem[(mem_wr_addr - 32'h1040_0000) >> 5] <= mem_wr_data;
                    if (mem_wr_addr[4:0] != 5'd0) wr_bad_addr <= wr_bad_addr + 1;
                end else begin
                    wr_bad_addr <= wr_bad_addr + 1;
                end
            end
        end
    end

    // ---------------------------------------------------------------- DUT
    wire irq, irq_done, irq_fault, irq_watchdog;
    wire [7:0] plic_irq;
    wire [14:0] fault_info;
    wire [7:0] cur_node;
    wire [83:0] score_done, score_busy, score_fault;
    wire [31:0] owner_status, prog_base, param_base;
    wire [7:0] prog_count, param_count;
    wire busy, quiescent;
    wire [7:0] head_count;
    // WP8 top ports added by the rewrite: output-ring sideband (T-04) and SoC event inputs.
    reg         ext_dma_done, ext_dma_error, ext_cam_frame, ext_vid_shell, ext_spool_event;
    reg         ring_ack_valid;
    reg  [31:0] ring_ack_len;
    wire [31:0] ring_wr_ptr, ring_rd_ptr, ring_free_bytes;

    eits_engine_top_full #(
        .CLK_MHZ(100), .RING_SIZE(RING_SIZE), .RECORD_BASE(RECORD_BASE),
        .OUT_RING_BASE(OUT_RING_BASE), .DMA_TIMEOUT(DMA_TMO), .DP_RST_STRETCH(8),
        // WP8: the engine stall watchdog (6000) must stay above the 4096 CSR watchdog so the two
        // sources of cause 0x04 can be told apart (B4 = CSR source 2, B5 = engine source 0)
        .ENG_WD_CYCLES(ENG_WD), .NODE_MAX_CYCLES(NODE_MAX)
    ) u_dut (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .host_valid(host_valid), .host_is_param(host_is_param),
        .host_index(host_index), .host_wdata(host_wdata),
        .desc_written(desc_written), .param_written(param_written),
        .param_all_valid(param_all_valid),
        .mem_rd_req_valid(mem_rd_req_valid), .mem_rd_req_ready(mem_rd_req_ready),
        .mem_rd_req_addr(mem_rd_req_addr), .mem_rd_req_beats(mem_rd_req_beats),
        .mem_rd_data_ready(mem_rd_data_ready),
        .mem_rd_data_valid(mem_rd_data_valid), .mem_rd_data(mem_rd_data),
        .mem_rd_data_last(mem_rd_data_last), .mem_rd_data_error(mem_rd_data_error),
        .mem_wr_valid(mem_wr_valid), .mem_wr_ready(mem_wr_ready),
        .mem_wr_addr(mem_wr_addr), .mem_wr_data(mem_wr_data),
        .mem_wr_mask(mem_wr_mask),
        .mem_wr_last(mem_wr_last), .mem_wr_rsp_done(mem_wr_rsp_done),
        .mem_wr_rsp_error(wr_rsp_err),
        .ring_ack_valid(ring_ack_valid), .ring_ack_len(ring_ack_len),
        .ring_wr_ptr(ring_wr_ptr), .ring_rd_ptr(ring_rd_ptr), .ring_free_bytes(ring_free_bytes),
        .ext_dma_done(ext_dma_done), .ext_dma_error(ext_dma_error),
        .ext_cam_frame(ext_cam_frame), .ext_vid_shell(ext_vid_shell),
        .ext_spool_event(ext_spool_event),
        .irq(irq), .irq_done(irq_done), .irq_fault(irq_fault),
        .irq_watchdog(irq_watchdog), .plic_irq(plic_irq),
        .fault_info(fault_info), .cur_node(cur_node),
        .score_done(score_done), .score_busy(score_busy), .score_fault(score_fault),
        .owner_status(owner_status), .prog_base(prog_base), .param_base(param_base),
        .prog_count(prog_count), .param_count(param_count), .busy(busy),
        .quiescent(quiescent), .head_count(head_count)
    );

    // ---------------------------------------------------------------- output-ring consumer model (T-04)
    // WP8: a HEAD node commits one head record per (tile, group) command, so a whole HEAD node writes
    // far more than RING_SIZE unless the T-04 register block acknowledges the committed records.  The
    // old TB never needed it (one head per node).  The model drains everything written so far, one
    // commit later, with ack_len = wr_ptr - rd_ptr (the head-writer contract: ack_len <= used).
    always @(posedge clk) begin
        if (!rst_n) begin
            ring_ack_valid <= 1'b0;
            ring_ack_len   <= 32'd0;
        end else begin
            ring_ack_valid <= u_dut.tw_head_commit_valid;
            ring_ack_len   <= ring_wr_ptr - ring_rd_ptr;
        end
    end

    // ---------------------------------------------------------------- monitors (hierarchical, simulation only)
    integer total_cycles;
    integer drain_pops, drain_bad, node_done_cnt, conv_done_cnt, null_done_cnt, tc_done_cnt;
    // WP8: the canonical NULL-kernel instances (u_add/u_up/u_m6/u_m2/u_lif) are gone; the non-conv
    // executor u_nc is the only NULL path now, so these count its accepted input beats per op/profile.
    integer add_beats, up_beats, m6_beats, m2_beats, lif_beats;
    reg [3:0] nc_op_run, nc_prof_run;
    integer dw_flag_bad, dw_asym_seen;                            // DW stride flags at the source hub
    integer pop_after_done_bad;
    integer pre_beats;                                            // source pool preload beats since the last datapath reset
    integer join_bad, join_low, join_cmds;                        // F17: numeric domain join certificate wiring
    integer quiet_bad;                                            // quiescent while a datapath reset is active or starting
    integer dp_low_cnt, dp_low_min;                               // datapath reset low time (cycles with rst_n high)
    integer perf_t0, perf_node_tb;                                // R-EX-10 independent per-node cycle measurement
    reg  [31:0] perf_cnt_tb;                                      // independent latch-to-done cycle counter
    integer perf_exp [0:255];
    reg     perf_seen [0:255];
    reg     rev_pat_en;                                           // drain/head pattern scenarios
    integer rev_pop_cnt, rev_pat_bad;
    reg [7:0] done_ops [0:63];
    reg [7:0] done_nodes [0:63];
    reg       x_seen;
    // WP8: capture of the first committed head record in ring-write order (payload beats, then the
    // head beat).  The head record is v2 now (group + tile origin, no absolute payload address), and
    // a multi-command HEAD node commits one head per (tile, group), so the old "ring offset 0" probe
    // is replaced by this commit-ordered capture.
    localparam integer CAPMAX = 256;                              // 192 payload beats + head
    reg [255:0] cap_data [0:CAPMAX-1];
    reg [31:0]  cap_addr [0:CAPMAX-1];
    integer     cap_cnt;
    reg         cap_done;
    // first-observation capture for diagnosis (the tile controller's obs code is current-only)
    reg [7:0]   tc_obs_code_cap;
    reg         tc_obs_seen;
    reg         tc_csrc_cap, tc_cwt_cap, tc_cout_cap;
    reg [63:0]  tc_gen_cap, tc_lease_cap;
    reg [334:0] tc_desc_cmd_cap, tc_desc_live_cap, tc_desc_own0_cap, tc_desc_own1_cap;
    reg [7:0]   tc_plan_bits_cap;
    reg [19:0]  tc_plan_diag_cap;
    // fault source coverage (cycles asserted); see the final coverage check
    integer cov_hub, cov_par, cov_os, cov_od, cov_tcW, cov_tcO, cov_rq, cov_rqcoh, cov_maccoh, cov_oW, cov_oO,
            cov_rW, cov_rO, cov_rl, cov_rsperr, cov_wbld, cov_wbcmd, cov_osop, cov_rltmo, cov_rlproto, cov_rldma;
    integer ci;

    function [383:0] pat384(input [7:0] p);
        integer l; reg [6:0] v; reg [383:0] r;
        begin
            r = 384'd0;
            for (l = 0; l < 12; l = l + 1) begin
                v = p*3 + l*17;
                r[32*l +: 32] = {25'd0, v};
            end
            pat384 = r;
        end
    endfunction
    function [31:0] pat_word(input integer p, input integer l);
        reg [6:0] v;
        begin
            v = p*3 + l*17;
            pat_word = {25'd0, v};
        end
    endfunction

    // CRC-8 of the descriptor payload (poly 0x07, init 0xFF, bits 127:8 MSB first), same as
    // eits_p10_crc8_120 and gen_engine_vectors.crc8_120
    function [7:0] crc8_120(input [127:0] d);
        integer b; reg [7:0] c;
        begin
            c = 8'hFF;
            for (b = 127; b >= 8; b = b - 1) begin
                if (c[7] ^ d[b]) c = (c << 1) ^ 8'h07;
                else             c = c << 1;
            end
            crc8_120 = c;
        end
    endfunction
    // WP8: node_exec selects the node op from the descriptor (the skeleton top took it from the record
    // META, which is why the vector generator overlaid only the META op).  The forced-HEAD scenarios
    // overlay the descriptor op instead (and still select the HEAD META bundle, so both agree).
    function [127:0] desc_with_op(input [127:0] d, input [3:0] op);
        reg [127:0] v;
        begin
            v = d;
            v[111:108] = op;
            v[7:0] = crc8_120(v);
            desc_with_op = v;
        end
    endfunction

    // WP8: a node drains H x W x G pixels in total (T x G commands, one tile each); exp_node_mem[node]
    // holds the pixel count of the first command tile only (that is what the skeleton ran).
    function [31:0] exp_node_pops(input [7:0] n);
        begin
            exp_node_pops = {22'd0, desc_mem[n][55:46]} * {22'd0, desc_mem[n][45:36]} *
                            {26'd0, desc_mem[n][29:26]};
        end
    endfunction

    reg guard_seen;
    reg setup_seen;
    always @(posedge clk) begin
        if (!rst_n) setup_seen <= 1'b0;
        else if (u_dut.par_setup_valid && u_dut.par_setup_ready && !setup_seen) begin
            setup_seen <= 1'b1;
            $display("TRACE setup t=%0t kind=%b fmt=%b pix=%0d th=%0d tw=%0d node=%0d tmpl_x=%b cmd_x=%b chk=%b tmplok=%b",
                     $time, u_dut.par_setup_command[1861:1860], u_dut.par_setup_command[2092:2091],
                     u_dut.par_setup_command[2445:2437], u_dut.par_setup_command[2404:2389],
                     u_dut.par_setup_command[2420:2405], u_dut.par_setup_command[2487:2480],
                     (^u_dut.u_nx.tmpl_q) === 1'bx, (^u_dut.par_setup_command) === 1'bx,
                     u_dut.u_nx.chk_ok_q, u_dut.u_nx.tmpl_ok_q);
        end
    end
    always @(posedge clk) begin
        if (!rst_n) guard_seen <= 1'b0;
        else if (u_dut.guard_any_q && !guard_seen) begin
            guard_seen <= 1'b1;
            $display("TRACE guard t=%0t wb=%b wl=%b sl=%b nc=%b rl=%b dm=%b tw=%b nd=%b nxf=%b memerr=%b oscfault=%b parfault=%b tcfault=%h",
                     $time, u_dut.wb_fault_w, u_dut.wl_fault_w, u_dut.sl_fault_w, u_dut.nc_fault_w,
                     u_dut.rl_fault, u_dut.dm_fault_w, u_dut.tw_fault_w, u_dut.nd_fault, u_dut.u_nx.fault_q,
                     u_dut.mem_wr_rsp_error, u_dut.os_fault, u_dut.par_fault, u_dut.u_tc.local_sticky_q);
        end
    end
    always @(posedge clk) begin
        if (!rst_n) begin tc_obs_seen <= 1'b0; tc_obs_code_cap <= 8'd0; end
        else if (u_dut.tc_obs_W && !tc_obs_seen) begin
            tc_obs_seen     <= 1'b1;
            tc_obs_code_cap <= u_dut.u_tc.obs_current_code;
            tc_csrc_cap     <= u_dut.u_tc.c_source_match;
            tc_cwt_cap      <= u_dut.u_tc.c_weight_match;
            tc_cout_cap     <= u_dut.u_tc.c_output_match;
            tc_gen_cap      <= u_dut.pool_generation_w[63:0];
            tc_lease_cap    <= u_dut.u_tc.cmd_config[1827:1764];
            tc_desc_cmd_cap  <= u_dut.u_tc.cmd_config[2555:2221];
            tc_desc_live_cap <= u_dut.os_ctl_descriptor;
            tc_desc_own0_cap <= u_dut.u_os.owner_typed_descriptors[0 +: 335];
            tc_desc_own1_cap <= u_dut.u_os.owner_typed_descriptors[335 +: 335];
            tc_plan_bits_cap <= { (u_dut.u_tc.plan_record[31:0]  == u_dut.u_tc.command_q[95:64]),
                                   (u_dut.u_tc.plan_record[95:32] == u_dut.u_tc.command_q[63:0]),
                                   (u_dut.u_tc.plan_record[159:96]== u_dut.u_tc.command_q[1827:1764]),
                                   (u_dut.u_tc.plan_record[223:160]==u_dut.u_tc.command_q[1575:1512]),
                                   (u_dut.u_tc.plan_record[239:224]==u_dut.u_tc.s_issue_q),
                                   (u_dut.u_tc.plan_record[239:224] < u_dut.u_tc.input_limit),
                                   (u_dut.u_tc.plan_record[268]    == u_dut.u_tc.command_q[1898]),
                                   (u_dut.u_tc.plan_record[284:269]==u_dut.u_tc.plan_tail) };
            tc_plan_diag_cap <= { (u_dut.u_tc.command_q[1861:1860]==2'd0), u_dut.u_tc.command_valid_q,
                                   u_dut.u_tc.s_issue_q[8:0], u_dut.u_tc.input_limit[9:0] };
            $display("TRACE tc_obs t=%0t code=%0d cmd_desc=%h live_ctl_desc=%h store_region0_desc=%h eq_cmd_store=%b tgt=%0d store_phase=%h reg_phases=%h tc_phase=%0d",
                     $time, u_dut.u_tc.obs_current_code,
                     u_dut.u_tc.cmd_config[2555:2221], u_dut.os_ctl_descriptor,
                     u_dut.u_os.owner_typed_descriptors[0 +: 335],
                     (u_dut.u_tc.cmd_config[2555:2221] === u_dut.u_os.owner_typed_descriptors[0 +: 335]),
                     u_dut.os_write_target, u_dut.os_owner_bank_phase, u_dut.os_owner_region_phases,
                     u_dut.u_tc.phase_q);
            $display("TRACE plan bits {base,job,gen,lease,idx,idxlim,s1,tail}=%b dense=%b cmd_valid=%b s_issue=%0d input_limit=%0d pidx=%0d",
                     { (u_dut.u_tc.plan_record[31:0]  == u_dut.u_tc.command_q[95:64]),
                       (u_dut.u_tc.plan_record[95:32] == u_dut.u_tc.command_q[63:0]),
                       (u_dut.u_tc.plan_record[159:96]== u_dut.u_tc.command_q[1827:1764]),
                       (u_dut.u_tc.plan_record[223:160]==u_dut.u_tc.command_q[1575:1512]),
                       (u_dut.u_tc.plan_record[239:224]==u_dut.u_tc.s_issue_q),
                       (u_dut.u_tc.plan_record[239:224] < u_dut.u_tc.input_limit),
                       (u_dut.u_tc.plan_record[268]    == u_dut.u_tc.command_q[1898]),
                       (u_dut.u_tc.plan_record[284:269]==u_dut.u_tc.plan_tail) },
                     (u_dut.u_tc.command_q[1861:1860]==2'd0), u_dut.u_tc.command_valid_q,
                     u_dut.u_tc.s_issue_q, u_dut.u_tc.input_limit, u_dut.u_tc.plan_record[239:224]);
            $display("TRACE handshake tc_phase=%0d cmdv=%b cmdr=%b planv=%b planr=%b cvalid=%b par_phase=%0d par_cmdv=%b par_planv=%b setup_ready=%b release_ready=%b dp_rst=%b guard=%b sticky=%b nxfault=%b",
                     u_dut.u_tc.phase_q, u_dut.u_tc.cmd_valid, u_dut.u_tc.cmd_ready,
                     u_dut.u_tc.plan_valid, u_dut.u_tc.plan_ready, u_dut.u_tc.command_valid_q,
                     u_dut.u_par.phase_q, u_dut.par_cmd_valid, u_dut.par_plan_valid,
                     u_dut.par_setup_ready, u_dut.par_release_ready, u_dut.dp_rst_n,
                     u_dut.guard_any_q, u_dut.u_tc.local_sticky_q, u_dut.u_nx.fault_q);
        end
    end

    // WP8: heads are committed per command.  Capture the ring-write beats up to the first commit: the
    // payload beats first, the head beat last (the head writer writes the head after every payload ack).
    always @(posedge clk) begin
        if (!rst_n) begin
            cap_cnt  <= 0;
            cap_done <= 1'b0;
        end else begin
            if (u_dut.tw_head_commit_valid) cap_done <= 1'b1;
            if (!cap_done && mem_wr_valid && mem_wr_ready &&
                (mem_wr_addr >= OUT_RING_BASE) && (mem_wr_addr < OUT_RING_BASE + RING_SIZE)) begin
                if (cap_cnt < CAPMAX) begin
                    cap_data[cap_cnt] <= mem_wr_data;
                    cap_addr[cap_cnt] <= mem_wr_addr;
                end
                cap_cnt <= cap_cnt + 1;
            end
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            total_cycles <= 0;
        end else begin
            total_cycles <= total_cycles + 1;
            if (total_cycles > maxcyc) begin
                $display("FAIL: global cycle limit %0d reached", maxcyc);
                errors = errors + 1;
                finish_tb;
            end
            if ((^{busy, fault_info, score_done, quiescent}) === 1'bx) begin
                x_seen <= 1'b1;
            end
            // old probe: u_dut.os_rsp_valid/os_rsp_ready/os_rsp_payload (output store drain response)
            // new probe: u_dut.tw_rsp_valid/tw_rsp_ready/tw_rsp_payload (the tensor writer is the store
            // drain client now; the response nets are the same wires, renamed after their consumer).
            // The drain response carries the command group: group 0 holds the record-template bias/M/SH,
            // groups g > 0 hold the PARAM_FETCH block, which the DDR model serves as zero (weight stage
            // below the record bundle) -> the requant is 0.  Node/group selectors are bookkeeping only.
            if (u_dut.tw_rsp_valid && u_dut.tw_rsp_ready) begin
                drain_pops <= drain_pops + 1;
                if (!rev_pat_en && (u_dut.tw_rsp_payload !==
                                    ((u_dut.u_nx.r_g == 4'd0) ? exp_rq_mem[u_dut.u_nx.node_q] : 384'd0))) begin
                    if (drain_bad == 0)
                        $display("DRAIN MISMATCH node=%0d group=%0d pix=%0d got=%h exp=%h", u_dut.u_nx.node_q,
                                 u_dut.u_nx.r_g, drain_pops, u_dut.tw_rsp_payload,
                                 (u_dut.u_nx.r_g == 4'd0) ? exp_rq_mem[u_dut.u_nx.node_q] : 384'd0);
                    drain_bad <= drain_bad + 1;
                end
                if (rev_pat_en) begin
                    // the forced store value is pat384(write_local_pixel); a node-0 tile has 128 pixels,
                    // so the raster repeats the pattern every 128 pops (the pop counter is continuous)
                    if (u_dut.tw_rsp_payload !== pat384(rev_pop_cnt[6:0])) begin
                        if (rev_pat_bad == 0)
                            $display("PATTERN MISMATCH pop=%0d got=%h exp=%h", rev_pop_cnt, u_dut.tw_rsp_payload,
                                     pat384(rev_pop_cnt[6:0]));
                        rev_pat_bad <= rev_pat_bad + 1;
                    end
                    rev_pop_cnt <= rev_pop_cnt + 1;
                end
            end
            if (u_dut.tc_done_valid) begin tc_done_cnt <= tc_done_cnt + 1; join_cmds <= join_cmds + 1; end
            // source hub control: the DW stride flags must be the command's dw_sh2 (cmd[1894])
            // and dw_sw2 (cmd[1895]), addendum section 2 (the engine used to swap them).
            // old probe: u_dut.cmd_q -> u_dut.u_nx.tmpl_q (the captured record command of the node).
            if (u_dut.tc_src_ctl_valid && u_dut.tc_src_ctl_ready) begin
                if ((u_dut.u_hub.ctl_dw_sh2 !== u_dut.u_nx.tmpl_q[1894]) ||
                    (u_dut.u_hub.ctl_dw_sw2 !== u_dut.u_nx.tmpl_q[1895]))
                    dw_flag_bad <= dw_flag_bad + 1;
                if ((u_dut.u_nx.tmpl_q[1861:1860] == 2'd1) && (u_dut.u_nx.tmpl_q[1894] != u_dut.u_nx.tmpl_q[1895]))
                    dw_asym_seen <= dw_asym_seen + 1;
            end
            // non-conv and LIF executor input beats, classified by the op/profile latched at nc_start
            if (u_dut.nc_start) begin nc_op_run <= u_dut.nc_op; nc_prof_run <= u_dut.nc_profile; end
            if (u_dut.u_nc.rd_take && (nc_op_run == 4'd3) && (nc_prof_run == 4'd5))
                m6_beats <= m6_beats + 1;
            if (u_dut.u_nc.u_ext.rd_take) begin
                if (nc_op_run == 4'd1)                              add_beats <= add_beats + 1;
                else if (nc_op_run == 4'd4)                         up_beats  <= up_beats + 1;
                else if (nc_op_run == 4'd3 && nc_prof_run == 4'd6)  m2_beats  <= m2_beats + 1;
            end
            if (u_dut.u_lif.rd_take && (nc_op_run == 4'd2))
                lif_beats <= lif_beats + 1;
            // quiescent (S1.3) is never high while the datapath reset is active or starts in this cycle
            if ((quiescent === 1'b1) && ((dp_rst_n !== 1'b1) || (u_dut.seq_soft_reset !== 1'b0))) quiet_bad <= quiet_bad + 1;
            // datapath reset low time after CTRL.SOFT_RESET and after power-up (the CSR JOB_START_HOLD of 16 cycles is
            // sized for a stretch of 8)
            if (dp_rst_n === 1'b0) dp_low_cnt <= dp_low_cnt + 1;
            else if (dp_low_cnt != 0) begin
                if (dp_low_cnt < dp_low_min) dp_low_min <= dp_low_cnt;
                dp_low_cnt <= 0;
            end
            // F17: the numeric domain's join certificate input is the tile controller's output
            if (dp_rst_n) begin
                if (u_dut.u_nd.conv_join_drained !== u_dut.u_tc.conv_join_drained) join_bad <= join_bad + 1;
                if (u_dut.u_tc.conv_join_drained === 1'b0) join_low <= join_low + 1;
            end
            // R-EX-10: independent measurement, dispatch latch (node_exec: disp_valid while idle) .. the
            // node_done cycle inclusive.  old probe: u_dut.state_q == ST_IDLE && u_dut.disp_valid.
            // The TB counts the node's active cycles itself (perf_cnt_tb is aligned with the latch edge and
            // equals node_exec's perf counter definition, which counts from the latch to the node_done cycle).
            if (dp_rst_n && u_dut.nx_idle && u_dut.disp_valid && !u_dut.u_nx.fault_q) begin
                perf_cnt_tb  <= 32'd0;
                perf_node_tb <= u_dut.disp_node;
            end else if (dp_rst_n && u_dut.u_nx.act_q) begin
                perf_cnt_tb  <= perf_cnt_tb + 32'd1;
            end
            // node finished (one-cycle pulse to the sequencer); old probes u_dut.op_q/u_dut.node_q ->
            // u_dut.u_nx.op_q/u_dut.u_nx.node_q (the node context registers moved into node_exec)
            if (u_dut.node_done_w) begin
                perf_exp[perf_node_tb] <= perf_cnt_tb;
                perf_seen[perf_node_tb] <= 1'b1;
                if (node_done_cnt < 64) begin
                    done_ops[node_done_cnt] <= u_dut.u_nx.op_q;
                    done_nodes[node_done_cnt] <= u_dut.u_nx.node_q;
                end
                node_done_cnt <= node_done_cnt + 1;
                if ((u_dut.u_nx.op_q >= 8'd1) && (u_dut.u_nx.op_q <= 8'd4)) begin
                    null_done_cnt <= null_done_cnt + 1;
                end else begin
                    conv_done_cnt <= conv_done_cnt + 1;
                    if (!rev_pat_en && (drain_pops != exp_node_pops(u_dut.u_nx.node_q))) begin
                        $display("PIXEL COUNT MISMATCH node=%0d drained=%0d expected=%0d",
                                 u_dut.u_nx.node_q, drain_pops, exp_node_pops(u_dut.u_nx.node_q));
                        pop_after_done_bad <= pop_after_done_bad + 1;
                    end
                end
                drain_pops <= 0;
            end
        end
    end
    // source pool preload beats since the last datapath reset
    always @(posedge clk) begin
        if (!dp_rst_n) pre_beats <= 0;
        else if (u_dut.hub_load_valid && u_dut.hub_load_ready) pre_beats <= pre_beats + 1;
    end
    // fault source toggle coverage (R-EX-09 / CR-P0-11 compensation test)
    always @(posedge clk) begin
        if (rst_n) begin
            if (u_dut.hub_fault) cov_hub <= cov_hub + 1;
            if (u_dut.par_fault) cov_par <= cov_par + 1;
            if (u_dut.os_fault) cov_os <= cov_os + 1;
            if (u_dut.od_fault) cov_od <= cov_od + 1;
            if (u_dut.tc_obs_W) cov_tcW <= cov_tcW + 1;
            if (u_dut.tc_obs_O) cov_tcO <= cov_tcO + 1;
            if (u_dut.nd_rq_fault) cov_rq <= cov_rq + 1;
            if (u_dut.nd_rq_coh_fault) cov_rqcoh <= cov_rqcoh + 1;
            if (u_dut.nd_mac_coherence_fault) cov_maccoh <= cov_maccoh + 1;
            if (u_dut.nd_owner_obs_W) cov_oW <= cov_oW + 1;
            if (u_dut.nd_owner_obs_O) cov_oO <= cov_oO + 1;
            if (u_dut.nd_rq_obs_W) cov_rW <= cov_rW + 1;
            if (u_dut.nd_rq_obs_O) cov_rO <= cov_rO + 1;
            if (u_dut.rl_fault) cov_rl <= cov_rl + 1;
            if (u_dut.mem_wr_rsp_error) cov_rsperr <= cov_rsperr + 1;
            // old probes: u_dut.state_q == ST_WDONE / ST_WCMD / ST_OSC with wbc_pending_q / ctl_pending_q.
            // new probes: the weight loader's S_LDONE/S_RSP phases and the node_exec store-control reply state.
            if (u_dut.u_wl.state_q == WL_S_LDONE && u_dut.wb_load_done_valid && (u_dut.wb_load_done_error != 4'd0))
                cov_wbld <= cov_wbld + 1;
            if (u_dut.u_wl.state_q == WL_S_RSP && u_dut.wb_cmd_rsp_valid &&
                ((u_dut.wb_cmd_rsp_error != 4'd0) || (u_dut.wb_cmd_rsp_op != u_dut.u_wl.bop_q)))
                cov_wbcmd <= cov_wbcmd + 1;
            if (u_dut.u_nx.oc_q == NX_OC_RSP && u_dut.os_ctl_rsp_valid &&
                (u_dut.os_ctl_rsp_op != u_dut.u_nx.os_ctl_op_q))
                cov_osop <= cov_osop + 1;
            if (u_dut.rl_fault && u_dut.rl_error_kind == 4'd2) cov_rldma <= cov_rldma + 1;
            if (u_dut.rl_fault && u_dut.rl_error_kind == 4'd6) cov_rltmo <= cov_rltmo + 1;
            if (u_dut.rl_fault && u_dut.rl_error_kind == 4'd7) cov_rlproto <= cov_rlproto + 1;
        end
    end

    // pixel/lane varying data: the output store write value is replaced by a pattern that depends on the
    // local pixel (the plumbing vectors carry one value for every pixel of a tile, which hides the BSRAM
    // byte-enable defect of the retired sim/DPB.v and any pixel-order error)
    // The force is (re)applied on every store write of the pattern scenarios; when the scenario is
    // off nothing touches the net (the old unconditional release on every write transition was a
    // major vvp slowdown on the 61k-pixel drains).
    always @(u_dut.u_os.write_local_pixel or u_dut.u_os.write_valid) begin
        if (rev_pat_en && u_dut.u_os.write_valid) force u_dut.u_os.write_value = pat384(u_dut.u_os.write_local_pixel);
    end
    always @(rev_pat_en) begin
        if (!rev_pat_en) release u_dut.u_os.write_value;
    end

    // ---------------------------------------------------------------- helpers
    reg [31:0] rdv;
    integer i, t;

    task clear_counters;
        begin
            drain_pops = 0; drain_bad = 0; node_done_cnt = 0; conv_done_cnt = 0;
            null_done_cnt = 0; tc_done_cnt = 0; pop_after_done_bad = 0;
            add_beats = 0; up_beats = 0; m6_beats = 0; m2_beats = 0; lif_beats = 0;
            dw_flag_bad = 0; dw_asym_seen = 0;
        end
    endtask

    task do_reset;
        begin
            rst_n = 1'b0;
            psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;
            host_valid = 0; host_is_param = 0; host_index = 0; host_wdata = 0;
            head0_sel = 0; rd_err_arm = 0; rd_corrupt_arm = 0; rd_corrupt_section_arm = 0; rd_proto_arm = 0; rd_hold = 0; wr_rsp_err = 0;
            rsp_stuck = 0; rev_pat_en = 0;
            repeat (20) @(posedge clk);
            #1 rst_n = 1'b1;
            repeat (10) @(posedge clk);
        end
    endtask

    // wait until the engine is idle again after reset/soft reset (pool preload)
    task wait_quiescent(input integer limit, output integer ok);
        integer n;
        begin
            n = 0;
            while (!quiescent && n < limit) begin @(posedge clk); n = n + 1; end
            ok = (n < limit);
        end
    endtask

    // start a job (JOB_DESC then JOB_SUBMIT)
    task submit_job(input [7:0] start_node, input [1:0] model, input [31:0] job_id);
        begin
            apb_write(12'h010, {16'd0, 6'd0, model, start_node});
            apb_write(12'h014, job_id);
        end
    endtask

    // wait until the CSR left its busy states
    task wait_job_end(input integer limit, output integer completed);
        integer n;
        begin
            n = 0;
            while (!busy && n < 100) begin @(posedge clk); n = n + 1; end
            n = 0;
            while (busy && n < limit) begin @(posedge clk); n = n + 1; end
            completed = (n < limit);
            repeat (4) @(posedge clk);
        end
    endtask

    // submit a job and wait until the CSR leaves its busy states
    task run_job(input [7:0] start_node, input [1:0] model, input [31:0] job_id,
                 input integer limit, output integer completed);
        begin
            submit_job(start_node, model, job_id);
            wait_job_end(limit, completed);
        end
    endtask

    task soft_reset;
        integer ok;
        begin
            apb_write(12'h004, 32'h0000_0003);       // ENABLE | SOFT_RESET
            repeat (8) @(posedge clk);
            wait_quiescent(20000, ok);
            check(ok == 1, "engine idle again after CTRL.SOFT_RESET");
        end
    endtask

    // WP8 wait anchors: the top-level FSM states are gone.  Each task waits for the functional
    // equivalent phase of the new datapath and self-checks the wait (like the old n_wait_state).
    // old n_wait_state(ST_RUN) -> a node in flight with its dispatch checks passed
    task n_wait_active(input integer limit);
        integer n;
        begin
            n = 0;
            while (!(u_dut.u_nx.act_q && u_dut.u_nx.chk_ok_q) && !u_dut.node_fault_w && n < limit) begin @(posedge clk); n = n + 1; end
            check(n < limit, "wait for an active node (dispatch checks passed)");
        end
    endtask
    // old n_wait_state(ST_WDATA) -> the weight loader streams the node's weight rows
    task n_wait_wload(input integer limit);
        integer n;
        begin
            n = 0;
            while (u_dut.u_wl.state_q != WL_S_STREAM && !u_dut.node_fault_w && n < limit) begin @(posedge clk); n = n + 1; end
            check(n < limit, "wait for the weight stream");
        end
    endtask
    // old n_wait_state(ST_OSC) -> node_exec issued a store control op and waits for its reply
    task n_wait_osctl(input integer limit);
        integer n;
        begin
            n = 0;
            while (u_dut.u_nx.oc_q != NX_OC_RSP && !u_dut.node_fault_w && n < limit) begin @(posedge clk); n = n + 1; end
            check(n < limit, "wait for the store control reply window");
        end
    endtask
    // old n_wait_state(ST_DRAIN) -> the tensor writer drains the output store for the current command
    task n_wait_drain(input integer limit);
        integer n;
        begin
            n = 0;
            while (!((u_dut.u_nx.r_q == NX_R_TWREQ) || (u_dut.u_nx.r_q == NX_R_TWWAIT)) &&
                   !u_dut.node_fault_w && n < limit) begin
                @(posedge clk); n = n + 1;
            end
            check(n < limit, "wait for the tensor-writer drain");
        end
    endtask
    // a DDR write beat is on the write master (B2/B13 write-response error injection, stall s3)
    task n_wait_ddr_write(input integer limit);
        integer n;
        begin
            n = 0;
            while (!(u_dut.mem_wr_valid && u_dut.mem_wr_ready) && !u_dut.node_fault_w && n < limit) begin @(posedge clk); n = n + 1; end
            check(n < limit, "wait for a DDR write beat");
        end
    endtask
    // the tile controller has a command in flight
    task n_wait_tc(input integer limit);
        integer n;
        begin
            n = 0;
            while ((u_dut.u_tc.phase_q == 5'd0) && !u_dut.node_fault_w && n < limit) begin @(posedge clk); n = n + 1; end
            check(n < limit, "wait for a tile controller command");
        end
    endtask
    // the fault has been reported by the CSR (FAULT_INFO cause nonzero)
    task n_wait_fault_info(input integer limit, output integer ok);
        integer n;
        begin
            n = 0;
            while ((fault_info[7:0] == 8'h00) && n < limit) begin @(posedge clk); n = n + 1; end
            ok = (n < limit);
        end
    endtask

    // one-entry program table (table position 0) and CSR enable
    task load_table1(input [127:0] d, input [127:0] p);
        begin
            host_load(1'b0, 7'd0, d);
            host_load(1'b1, 7'd0, p);
            apb_write(12'h054, 32'd1);               // PROG_COUNT = 1
            apb_write(12'h004, 32'h0000_0001);       // ENABLE
            repeat (4) @(posedge clk);
        end
    endtask
    task load_one_node_table;
        begin
            load_table1(desc_one_mem[0], param_mem[0]);
        end
    endtask

    // the source pools were preloaded with 2 x 1024 hub load beats and the hub flags say so
    task check_preload(input string tag);
        begin
            check(pre_beats == POOL_BEATS, {tag, ": source pool preload issued 2 x 1024 hub load beats"});
            // old probes: u_dut.pool_loaded_r / u_dut.pool_mode_load_r (registers of the skeleton top).
            // WP8: in the new source loader the reset sweep only clears mode_load (the `loaded` flag now
            // means "a compute job committed its patch on this pool"), so the preload-complete condition
            // is sl_init_done plus known/lease_active set and load mode closed.
            check(u_dut.u_sl.sl_init_done == 1'b1 && u_dut.pool_mode_load_w == 2'b00 &&
                  u_dut.pool_mode_known_w == 2'b11 && u_dut.pool_lease_active_w == 2'b11,
                  {tag, ": source pool preload done, both pools known+leased, load mode closed"});
        end
    endtask

    // PERF_DATA of a node equals the independent dispatch-to-done measurement (R-EX-10)
    task check_perf(input [7:0] node, input string tag);
        reg [31:0] r;
        begin
            apb_write(12'h098, {25'd0, node[6:0]});
            apb_read(12'h09C, r);
            check(perf_seen[node] === 1'b1, {tag, ": a completed node was measured"});
            if (perf_seen[node] === 1'b1 && r != perf_exp[node])
                $display("INFO perf %0s node=%0d PERF_DATA=%0d measured=%0d diff=%0d", tag, node, r, perf_exp[node],
                         r - perf_exp[node]);
            check(r != 32'd0 && r == perf_exp[node], {tag, ": PERF_DATA equals the measured dispatch-to-done cycles"});
        end
    endtask

    // common checks after a clean one-node smoke job
    task check_clean_node(input [7:0] node, input integer job_id, input string tag);
        reg [31:0] r;
        begin
            apb_read(12'h018, r);
            check(r == job_id, {tag, ": JOB_DONE_ID"});
            apb_read(12'h00C, r);
            check(r[0] == 1'b1, {tag, ": IRQ_STATUS.JOB_DONE"});
            check(irq_done == 1'b1, {tag, ": irq_done"});
            apb_read(12'h020, r);
            check(r != 32'd0, {tag, ": CYCLES nonzero"});
            check(fault_info == 15'd0, {tag, ": no fault"});
            check(score_fault == 84'd0, {tag, ": scoreboard fault clear"});
            check(score_busy == 84'd0, {tag, ": scoreboard busy clear"});
            check(busy == 1'b0, {tag, ": busy clear"});
            // old probe: u_dut.state_q == ST_IDLE -> the node executor is idle
            check(u_dut.nx_idle == 1'b1, {tag, ": node executor idle"});
            check(u_dut.par_setup_ready == 1'b1, {tag, ": parent back in IDLE (release taken)"});
            check(u_dut.u_tc.phase_q == 5'd0, {tag, ": tile controller IDLE"});
            check(u_dut.wb_state == 3'd0 && !u_dut.wb_owned, {tag, ": weight bank released"});
            check(u_dut.os_owner_bank_phase == 2'd0, {tag, ": output store bank released"});
            check(u_dut.os_owner_region_phases == 16'd0, {tag, ": output store regions free"});
            check(drain_bad == 0, {tag, ": drained values equal the bias requant"});
            check(pop_after_done_bad == 0, {tag, ": drained pixel count per node"});
        end
    endtask

    // fault checks of a node stopped by the engine: cause, source field (0 = engine), IRQ, held S_ERR
    task check_engine_fault(input [7:0] cause, input string tag);
        begin
            check(fault_info[7:0] == cause && fault_info[9:8] == 2'd0, {tag, ": FAULT_INFO cause from the engine"});
            check(irq_fault == 1'b1, {tag, ": irq_fault"});
            // old probe: u_dut.state_q == ST_ERR -> node_exec holds its fault level until the datapath reset
            check(u_dut.node_fault_w == 1'b1, {tag, ": engine holds the fault until SOFT_RESET"});
        end
    endtask

    // CRC-32 (Ethernet reflected) over the captured payload words of the head ring
    function [31:0] crc32_step(input [31:0] c, input [7:0] b);
        integer j;
        reg [31:0] x;
        begin
            x = c ^ {24'd0, b};
            for (j = 0; j < 8; j = j + 1)
                x = (x >> 1) ^ (32'hEDB8_8320 & {32{x[0]}});
            crc32_step = x;
        end
    endfunction

    // head record v2 (WP8) of the first committed head and its payload, against exp_head.hex /
    // exp_node.hex / exp_rq.hex of `node`.  The record is captured at commit time (cap_data/cap_addr):
    // a HEAD node commits one head per (tile, group), so the old "ring offset 0" probe (ring_mem[0])
    // cannot stay valid after the ring wraps; the first commit is the first command (tile 0, group 0).
    task check_head_record(input integer node, input string tag);
        integer pixels, live, nbeats, bj, wj, nw, bad0, ncmds;
        reg [127:0] eh;
        reg [255:0] hbr, pb;
        reg [31:0] w32, hcrc, wexp;
        begin
            eh = exp_head_mem[node];
            pixels = exp_node_mem[node][8:0];
            live = exp_node_mem[node][16:12];
            nbeats = eh[95:64] / 32;
            ncmds = desc_mem[node][25:16] * desc_mem[node][29:26];
            hbr = cap_data[cap_cnt - 1];
            check(cap_cnt == nbeats + 1, {tag, ": payload beats + head beat captured up to the first commit"});
            check(wr_bad_addr == 0, {tag, ": write addresses inside the ring/heap"});
            check(hbr[31:0] == 32'h4548_4452, {tag, ": magic EHDR"});
            check(hbr[39:32] == 8'h02, {tag, ": version 2 (WP8 head record)"});
            check(hbr[47:40] == eh[111:104], {tag, ": model = record META model"});
            check(hbr[55:48] == eh[127:120], {tag, ": dtype (1 = S32 format)"});
            // WP8 head record v2: the flags field carries the tile FIRST/LAST flags (bit1 FIRST, bit0 LAST),
            // not the record META flags of the skeleton record.  The first committed head is command 0:
            // FIRST=1 and LAST=1 only when the node has a single command.
            check(hbr[63:56] == ((ncmds == 1) ? 8'h03 : 8'h02),
                  {tag, ": flags = tile FIRST/LAST of the first command"});
            check(hbr[95:64] == 32'd0, {tag, ": frame id"});
            check(hbr[103:96] == eh[103:96], {tag, ": node id"});
            check(hbr[111:104] == 8'd0, {tag, ": group (first command)"});
            check(hbr[119:112] == eh[7:0], {tag, ": channels"});
            // WP8 head record v2: word4 is the IMAGE H/W (the tensor writer latches tw_H/tw_W); the tile
            // position of the command is the tile_y/tile_x word checked below (old v1 record: tile H/W).
            check(hbr[143:128] == desc_mem[node][55:46], {tag, ": H of the image"});
            check(hbr[159:144] == desc_mem[node][45:36], {tag, ": W of the image"});
            // WP8 head record v2: byte_len is the true length in bytes (not rounded to whole beats); the
            // whole-beat padding is verified by the captured payload beat count and the CRC below.
            check(hbr[180:160] == pixels * live * 4,
                  {tag, ": byte_len = pixels x live lanes x 4 B (true length)"});
            check((nbeats * 32) >= (pixels * live * 4) && ((nbeats - 1) * 32) < (pixels * live * 4),
                  {tag, ": payload beats cover the true byte length"});
            check(hbr[191:181] == 11'd0, {tag, ": byte_len upper bits zero"});
            check(hbr[207:192] == 16'd0 && hbr[223:208] == 16'd0, {tag, ": tile origin (0,0) of the first command"});
            // payload address: the old field check hbr[223:192] == OUT_RING_BASE+32 became the real beat
            // addresses of the captured payload (the v2 record carries the tile origin instead)
            check(cap_addr[0] == OUT_RING_BASE + 32'd32, {tag, ": payload starts at head+32"});
            check(cap_addr[cap_cnt - 1] == OUT_RING_BASE, {tag, ": first head at the ring base"});
            // payload: pixel-major, live lanes per pixel, zero padded to whole beats.
            // Only when the first head was captured at all (otherwise the count check above is the failure).
            hcrc = 32'hFFFF_FFFF;
            nw = 0;
            bad0 = errors;
            for (bj = 0; bj < ((cap_cnt == nbeats + 1) ? nbeats : 0); bj = bj + 1) begin
                pb = cap_data[bj];
                if (cap_addr[bj] !== (OUT_RING_BASE + 32'd32 + 32'd32 * bj)) begin
                    $display("HEAD PAYLOAD ADDRESS node=%0d beat=%0d got=%h", node, bj, cap_addr[bj]);
                    errors = errors + 1;
                end
                for (wj = 0; wj < 8; wj = wj + 1) begin
                    w32 = pb[32*wj +: 32];
                    wexp = (nw < pixels * live) ? exp_rq_mem[node][32*(nw % live) +: 32] : 32'd0;
                    if (w32 !== wexp) begin
                        if (errors == bad0)
                            $display("HEAD PAYLOAD MISMATCH node=%0d word=%0d got=%h exp=%h", node, nw, w32, wexp);
                        errors = errors + 1;
                    end
                    nw = nw + 1;
                end
                for (wj = 0; wj < 32; wj = wj + 1) hcrc = crc32_step(hcrc, pb[8*wj +: 8]);
            end
            checks = checks + 1;
            check(nw == nbeats * 8, {tag, ": payload words"});
            check(hbr[255:224] == ~hcrc, {tag, ": CRC-32 of the padded payload"});
        end
    endtask

    // ---------------------------------------------------------------- scenarios
    integer done_flag, ok_i, e0, c0, k;
    reg [31:0] r1;

    task scen_smoke;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN smoke: one node (node 0, STEM)");
            do_reset;
            clear_counters;
            host_load(1'b0, 7'd0, desc_one_mem[0]);
            host_load(1'b1, 7'd0, param_mem[0]);
            repeat (5) @(posedge clk);
            check(desc_written == 84'd1, "smoke: only descriptor 0 written");
            check(param_written == 84'd1, "smoke: only parameter 0 written");
            check(param_all_valid == 1'b0, "smoke: param_all_valid low (84 parameters not loaded)");
            apb_write(12'h054, 32'd1);               // PROG_COUNT = 1
            apb_write(12'h004, 32'h0000_0001);       // ENABLE
            apb_read(12'h054, rdv);
            check(rdv == 32'd1, "smoke: PROG_COUNT readback");
            wait_quiescent(20000, ok_i);
            check(ok_i == 1, "smoke: source pool preload completes");
            check_preload("smoke");
            run_job(8'd0, 2'd0, 32'hA5, JOB_LIMIT, done_flag);
            check(done_flag == 1, "smoke: job finishes before the timeout");
            $display("INFO smoke: fault_info=%h busy=%b nx_idle=%b act=%b node=%0d op=%0d r_q=%0d ws_q=%0d x_q=%0d chk_ok=%b tmpl_ok=%b tc_phase=%0d tc_obs=%0d tc_sticky=%b os_fault=%b par_fault=%b hub_fault=%b dm_fault=%b wl_fault=%b sl_fault=%b",
                     fault_info, busy, u_dut.nx_idle, u_dut.u_nx.act_q, u_dut.u_nx.node_q, u_dut.u_nx.op_q,
                     u_dut.u_nx.r_q, u_dut.u_nx.ws_q, u_dut.u_nx.x_q, u_dut.u_nx.chk_ok_q, u_dut.u_nx.tmpl_ok_q,
                     u_dut.u_tc.phase_q, tc_obs_code_cap, u_dut.u_tc.local_sticky_q, u_dut.os_fault,
                     u_dut.par_fault, u_dut.hub_fault, u_dut.dm_fault_w, u_dut.wl_fault_w, u_dut.sl_fault_w);
            $display("INFO smoke tc match: src=%b wt=%b out=%b pool_gen=%h cmd_lease=%h wb_state=%0d wb_owned=%b wb_rows=%0d os_bankph=%0d os_regph=%h",
                     tc_csrc_cap, tc_cwt_cap, tc_cout_cap, tc_gen_cap, tc_lease_cap, u_dut.wb_state, u_dut.wb_owned,
                     u_dut.wb_allocated_rows, u_dut.os_owner_bank_phase, u_dut.os_owner_region_phases);
            $display("INFO smoke desc: cmd=%h live=%h own0=%h own1=%h eq_cmd_live=%b eq_cmd_own0=%b",
                     tc_desc_cmd_cap, tc_desc_live_cap, tc_desc_own0_cap, tc_desc_own1_cap,
                     (tc_desc_cmd_cap === tc_desc_live_cap), (tc_desc_cmd_cap === tc_desc_own0_cap));
            check_clean_node(8'd0, 32'hA5, "smoke");
            check(score_done == 84'd1, "smoke: scoreboard done = node 0 only");
            check(node_done_cnt == 1 && conv_done_cnt == 1, "smoke: exactly one conv node completed");
            // WP8: node_exec runs the whole T x G raster of the node (480 tiles for node 0), one tile
            // controller command per tile/group (old skeleton: one template command per node)
            check(tc_done_cnt == {22'd0, desc_one_mem[0][25:16]} * {26'd0, desc_one_mem[0][29:26]},
                  "smoke: one tile controller command per tile/group of the node");
            check(drain_pops == 0, "smoke: drain counter cleared at node end");
            check(head_count == 8'd0, "smoke: no head record for a non-HEAD node");
            // WP8: a conv node writes its S8 tensor to the tensor heap (W0), never to the output ring.
            // old check: wr_count == 0 ("no DDR write for a non-HEAD node (skeleton)").
            check(wr_ring_count == 0, "smoke: no output-ring write for a non-HEAD node");
            check(wr_heap_count > 0, "smoke: the S8 tensor of the node was written to the tensor heap");
            check(wr_bad_addr == 0, "smoke: no bad write address");
            check_perf(8'd0, "smoke");
            $display("SCEN smoke: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    task scen_fault;
        integer t_start, t_fault;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN fault: injected faults, CTRL.SOFT_RESET recovery");
            do_reset;
            clear_counters;
            load_one_node_table;
            wait_quiescent(20000, ok_i);
            check(ok_i == 1, "fault: source pool preload completes");
            if (fcase == 0 || fcase == 1) begin
                // --- B1: DMA read error on the next record burst -> FAULT 0x07
                rd_err_arm = 1'b1;
                run_job(8'd0, 2'd0, 32'hB1, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B1: job ends");
                check(fault_info[7:0] == 8'h07 && fault_info[9:8] == 2'd0, "fault B1: cause 0x07 (DMA error) from the engine");
                check(score_fault[0] == 1'b1 && score_done == 84'd0, "fault B1: node 0 faulted, not done");
                check(irq_fault == 1'b1, "fault B1: irq_fault");
                apb_read(12'h01C, r1);
                check(r1[7:0] == 8'h07, "fault B1: FAULT_INFO register");
                // old probe u_dut.state_q == ST_ERR -> node_exec fault level
                check(u_dut.node_fault_w == 1'b1, "fault B1: engine holds the fault");
                check(u_dut.rl_error_kind == 4'd2, "fault B1: record loader error kind DMA");
                soft_reset;
                check(fault_info == 15'd0 && score_fault == 84'd0, "fault B1: FAULT_INFO and scoreboard cleared by SOFT_RESET");
                // old probe u_dut.node_fault_q -> node_fault_w
                check(u_dut.node_fault_w == 1'b0, "fault B1: engine fault cleared by the datapath reset");
                clear_counters;
                run_job(8'd0, 2'd0, 32'hB2, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B1 rerun: job ends");
                check_clean_node(8'd0, 32'hB2, "fault B1 rerun");
                check(score_done == 84'd1, "fault B1 rerun: node 0 done");
            end
            if (fcase == 0 || fcase == 2) begin
                // --- B2: DDR write response error while a write of the node is in flight -> FAULT 0x07.
                // WP8: the top forwards mem_wr_rsp_error only to the owner of an outstanding write (ddr_mux
                // wr_err_w), so the old "pulse it in ST_RUN" stimulus (a node with no write at all) cannot
                // produce a write-response fault.  Rebuilt through the real DDR interface on the real HEAD
                // node 59 (1 pixel, S32, it writes a payload and a head record): wait for a write handshake
                // and pulse the error; the head writer raises the DMA cause 0x07.
                clear_counters;
                load_table1(n59_desc[0], n59_param[0]);
                repeat (4) @(posedge clk);
                submit_job(8'd0, 2'd1, 32'hC1);
                n_wait_ddr_write(JOB_LIMIT);
                @(posedge clk); #1 wr_rsp_err = 1'b1;
                @(posedge clk); #1 wr_rsp_err = 1'b0;
                k = 0;
                while (busy && k < 20000) begin @(posedge clk); k = k + 1; end
                check(k < 20000, "fault B2: job ends");
                check(fault_info[7:0] == 8'h07 && fault_info[9:8] == 2'd0, "fault B2: cause 0x07 (DMA write response error)");
                check(score_fault[0] == 1'b1, "fault B2: node 0 faulted");
                soft_reset;
                load_one_node_table;                          // back to the node-0 CONV table
                repeat (4) @(posedge clk);
                clear_counters;
                run_job(8'd0, 2'd0, 32'hC2, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B2 rerun: job ends");
                check_clean_node(8'd0, 32'hC2, "fault B2 rerun");
            end
            if (fcase == 0 || fcase == 3) begin
                // --- B3: hung record fetch -> the record loader DMA timeout (FAULT 0x07, review E-06), which
                //         must precede the CSR watchdog (default 4096): Spec D.5 makes 0x07 normative for every
                //         DMA timeout, the engine instance uses DMA_TIMEOUT = 1024 < the minimum WATCHDOG 2048
                clear_counters;
                rd_hold = 1'b1;
                submit_job(8'd0, 2'd0, 32'hD1);
                t_start = total_cycles;
                wait_job_end(60000, done_flag);       // the loader timeout is ~1024 cycles
                t_fault = total_cycles - t_start;
                check(done_flag == 1, "fault B3: job ends by the DMA timeout");
                check(fault_info[7:0] == 8'h07 && fault_info[9:8] == 2'd0, "fault B3: cause 0x07 (DMA timeout) from the engine, not the CSR watchdog");
                check(u_dut.rl_error_kind == 4'd6, "fault B3: record loader error kind TIMEOUT");
                check(t_fault >= DMA_TMO && t_fault < DMA_TMO + 500, "fault B3: the DMA timeout fires after DMA_TIMEOUT (1024) cycles, far below the CSR watchdog");
                check(irq_fault == 1'b1 && irq_watchdog == 1'b0, "fault B3: irq_fault, no irq_watchdog");
                check(u_dut.node_fault_w == 1'b1, "fault B3: engine holds the fault");
                rd_hold = 1'b0;
                soft_reset;
                clear_counters;
                run_job(8'd0, 2'd0, 32'hD2, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B3 rerun: job ends");
                check_clean_node(8'd0, 32'hD2, "fault B3 rerun");
                check(score_done == 84'd1, "fault B3 rerun: node 0 done");
            end
            if (fcase == 0 || fcase == 3) begin
                // --- B3b: the same hang with the minimum supported WATCHDOG (2048): 0x07 still wins
                clear_counters;
                apb_write(12'h06C, 32'd2048);
                rd_hold = 1'b1;
                run_job(8'd0, 2'd0, 32'hD3, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B3b: job ends");
                check(fault_info[7:0] == 8'h07 && fault_info[9:8] == 2'd0, "fault B3b: cause 0x07 at WATCHDOG=2048 (DMA timeout < minimum watchdog)");
                rd_hold = 1'b0;
                apb_write(12'h06C, 32'd4096);
                soft_reset;
            end
            if (fcase == 0 || fcase == 4) begin
                // --- B4: a stalled job with no local timeout -> CSR watchdog (FAULT 0x04, source CSR)
                // WP8: the old stimulus (freeze the bank load handshake) is caught by the weight loader's
                // BANK_TIMEOUT (0x09) within 64 cycles now, so it can no longer reach the CSR watchdog.
                // Rebuilt on a handshake that has no local timeout: hold the tensor-writer completion.
                // The node cannot advance, no DMA is involved and only the CSR watchdog can fire.
                clear_counters;
                submit_job(8'd0, 2'd0, 32'hD4);
                n_wait_active(JOB_LIMIT);
                force u_dut.tw_done_valid = 1'b0;
                wait_job_end(60000, done_flag);
                release u_dut.tw_done_valid;
                check(done_flag == 1, "fault B4: job ends by the CSR watchdog");
                check(fault_info[7:0] == 8'h04 && fault_info[9:8] == 2'd2, "fault B4: cause 0x04 from the CSR watchdog");
                check(irq_watchdog == 1'b1, "fault B4: irq_watchdog");
                // old probe u_dut.state_q == ST_WDATA ("stuck in the weight stream") -> the node is still
                // in flight, holding its command raster
                check(u_dut.u_nx.act_q == 1'b1, "fault B4: the node is still stopped in its command raster");
                soft_reset;
                clear_counters;
                run_job(8'd0, 2'd0, 32'hD5, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B4 rerun: job ends");
                check_clean_node(8'd0, 32'hD5, "fault B4 rerun");
                check(score_done == 84'd1, "fault B4 rerun: node 0 done");
            end
            if (fcase == 0 || fcase == 5) begin
                // --- B5: the same hang with the CSR watchdog out of the way -> engine stall watchdog
                // (FAULT 0x04, source engine).  WP8: the stall watchdog is the top's ENG_WD_CYCLES counter
                // (cleared by engine_progress while a node is in flight); holding the tensor-writer
                // completion stops progress, so after ENG_WD_CYCLES the collector reports 0x04 and
                // node_exec stops the node.
                clear_counters;
                apb_write(12'h06C, 32'h0010_0000);
                submit_job(8'd0, 2'd0, 32'hD6);
                n_wait_active(JOB_LIMIT);
                force u_dut.tw_done_valid = 1'b0;
                wait_job_end(60000, done_flag);
                release u_dut.tw_done_valid;
                check(done_flag == 1, "fault B5: job ends by the engine watchdog");
                check_engine_fault(8'h04, "fault B5 (stall watchdog)");
                apb_write(12'h06C, 32'd4096);
                soft_reset;
                clear_counters;
                run_job(8'd0, 2'd0, 32'hD7, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B5 rerun: job ends");
                check_clean_node(8'd0, 32'hD7, "fault B5 rerun");
            end
            if (fcase == 0 || fcase == 6) begin
                // --- B6: corrupted command section beat -> payload CRC error of the
                //         record loader is FAULT 0x09 (not a DMA error)
                clear_counters;
                rd_corrupt_section_arm = 1'b1;
                run_job(8'd0, 2'd0, 32'hD8, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B6: job ends");
                check(fault_info[7:0] == 8'h09 && fault_info[9:8] == 2'd0, "fault B6: cause 0x09 (record error)");
                check(u_dut.rl_error_kind == 4'd4, "fault B6: record loader error kind CRC");
                soft_reset;
                clear_counters;
                run_job(8'd0, 2'd0, 32'hD9, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B6 rerun: job ends");
                check_clean_node(8'd0, 32'hD9, "fault B6 rerun");
            end
            if (fcase == 0 || fcase == 7) begin
                // --- B7: DMA beat/last protocol violation of the returned stream is a DMA error: FAULT 0x07
                clear_counters;
                rd_proto_arm = 1'b1;
                run_job(8'd0, 2'd0, 32'hDA, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B7: job ends");
                check(fault_info[7:0] == 8'h07 && fault_info[9:8] == 2'd0, "fault B7: cause 0x07 (DMA protocol error)");
                check(u_dut.rl_error_kind == 4'd7, "fault B7: record loader error kind PROTO");
                soft_reset;
                clear_counters;
                run_job(8'd0, 2'd0, 32'hDB, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B7 rerun: job ends");
                check_clean_node(8'd0, 32'hDB, "fault B7 rerun");
            end
            if (fcase == 0 || fcase == 8) begin
                // --- B8: a canonical sub-block observation (tile controller sees a weight binding that no longer
                //         matches) is FAULT 0x09, never the canonical obs code
                clear_counters;
                submit_job(8'd0, 2'd0, 32'hDC);
                n_wait_tc(JOB_LIMIT);          // old n_wait_state(ST_RUN): a tile controller command is in flight
                force u_dut.wb_layer_valid = 1'b0;
                k = 0;
                while (busy && k < 20000) begin @(posedge clk); k = k + 1; end
                release u_dut.wb_layer_valid;
                check(k < 20000, "fault B8: job ends");
                check(fault_info[7:0] == 8'h09 && fault_info[9:8] == 2'd0, "fault B8: cause 0x09 (tile controller observation)");
                check(u_dut.u_tc.local_sticky_q == 1'b1, "fault B8: the canonical tile controller latched the observation");
                soft_reset;
                clear_counters;
                run_job(8'd0, 2'd0, 32'hDD, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B8 rerun: job ends");
                check_clean_node(8'd0, 32'hDD, "fault B8 rerun");
            end
            if (fcase == 0 || fcase == 9) begin
                // --- B9: a drain fault is reported as FAULT 0x08 (ring/size), not 0x09
                clear_counters;
                submit_job(8'd0, 2'd0, 32'hDE);
                n_wait_active(JOB_LIMIT);
                // old probe: u_dut.od_fault (the skeleton output drain's fault, feeding the top FSM cause
                // 0x08).  In the new top od_fault only feeds the cf_od collector net; the drain/tensor-writer
                // fault that node_exec consumes is u_dut.tw_fault_w / tw_fault_code_w (0x08 = ring/size).
                force u_dut.od_fault = 1'b1;
                force u_dut.tw_fault_w = 1'b1;
                force u_dut.tw_fault_code_w = 8'h08;
                repeat (3) @(posedge clk);
                release u_dut.od_fault;
                release u_dut.tw_fault_w;
                release u_dut.tw_fault_code_w;
                k = 0;
                while (busy && k < 20000) begin @(posedge clk); k = k + 1; end
                check(k < 20000, "fault B9: job ends");
                check(fault_info[7:0] == 8'h08 && fault_info[9:8] == 2'd0, "fault B9: cause 0x08 (drain fault)");
                soft_reset;
                clear_counters;
                run_job(8'd0, 2'd0, 32'hDF, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B9 rerun: job ends");
                check_clean_node(8'd0, 32'hDF, "fault B9 rerun");
            end
            if (fcase == 0 || fcase == 10) begin
                // --- B10: an unreachable FSM encoding is FAULT 0x0B (internal)
                clear_counters;
                submit_job(8'd0, 2'd0, 32'hE8);
                n_wait_active(JOB_LIMIT);
                // old probe: u_dut.state_q (skeleton top FSM, forced to an unreachable encoding).  The new
                // datapath FSM lives in the sub-blocks; the weight loader flags every state > S_HALT as
                // internal (0x0B), which is the functionally equivalent illegal-encoding probe.
                force u_dut.u_wl.state_q = 4'hF;
                repeat (3) @(posedge clk);
                release u_dut.u_wl.state_q;
                k = 0;
                while (busy && k < 20000) begin @(posedge clk); k = k + 1; end
                check(k < 20000, "fault B10: job ends");
                check(fault_info[7:0] == 8'h0B && fault_info[9:8] == 2'd0, "fault B10: cause 0x0B (invalid FSM state)");
                soft_reset;
                clear_counters;
                run_job(8'd0, 2'd0, 32'hE9, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B10 rerun: job ends");
                check_clean_node(8'd0, 32'hE9, "fault B10 rerun");
            end
            if (fcase == 0 || fcase == 11) begin
                // --- B11: per-node runaway ceiling: a node whose cycle counter reaches NODE_MAX_CYCLES is stopped
                //          at once (0x04, source engine), long before the stall watchdog could fire.
                // WP8: the ceiling lives in the top again (node_age_q, cleared whenever no node is in flight);
                // old probe u_dut.node_cyc_q -> u_dut.node_age_q.
                clear_counters;
                submit_job(8'd0, 2'd0, 32'hEA);
                n_wait_active(JOB_LIMIT);
                force u_dut.node_age_q = NODE_MAX - 32'd20;     // NODE_MAX_CYCLES - 20
                @(posedge clk); #1 release u_dut.node_age_q;
                k = 0;
                while (busy && k < 400) begin @(posedge clk); k = k + 1; end
                check(k < 400, "fault B11: the ceiling ends the job within 400 cycles (the stall watchdog needs 6000)");
                check_engine_fault(8'h04, "fault B11 (node ceiling)");
                soft_reset;
                clear_counters;
                run_job(8'd0, 2'd0, 32'hEB, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B11 rerun: job ends");
                check_clean_node(8'd0, 32'hEB, "fault B11 rerun");
            end
            if (fcase == 0 || fcase == 12) begin
                // --- B12: corrupted record HEADER beat (after SOFT_RESET the loader fetches the header first)
                //          -> header error of the record loader is FAULT 0x09 (not a DMA error)
                soft_reset;
                clear_counters;
                rd_corrupt_arm = 1'b1;
                run_job(8'd0, 2'd0, 32'hEC, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B12: job ends");
                check(fault_info[7:0] == 8'h09 && fault_info[9:8] == 2'd0, "fault B12: cause 0x09 (record header error)");
                check(u_dut.rl_error_kind == 4'd1, "fault B12: record loader error kind HEADER");
                soft_reset;
                clear_counters;
                run_job(8'd0, 2'd0, 32'hED, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B12 rerun: job ends");
                check_clean_node(8'd0, 32'hED, "fault B12 rerun");
            end
            if (fcase == 0 || fcase == 13) begin
                // --- B13: out-of-range START_NODE >= PROG_COUNT -> FAULT 0x01 (CSR)
                clear_counters;
                run_job(8'd1, 2'd0, 32'hEE, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B13: job ends");
                check(fault_info[7:0] == 8'h01 && fault_info[9:8] == 2'd2, "fault B13: cause 0x01 (invalid start_node from CSR)");
                soft_reset;
                clear_counters;
                run_job(8'd0, 2'd0, 32'hEF, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B13 rerun: job ends");
                check_clean_node(8'd0, 32'hEF, "fault B13 rerun");
            end
            if (fcase == 0 || fcase == 14) begin
                // --- B14: descriptor/record op/shape mismatch -> FAULT 0x02 (engine)
                clear_counters;
                host_load(1'b0, 7'd0, desc_with_op(desc_one_mem[0], 4'd2));
                repeat (2) @(posedge clk);
                run_job(8'd0, 2'd0, 32'hF2, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B14: job ends");
                check_engine_fault(8'h02, "fault B14 (op/shape mismatch)");
                soft_reset;
                load_one_node_table;
                wait_quiescent(20000, ok_i);
                clear_counters;
                run_job(8'd0, 2'd0, 32'hF3, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B14 rerun: job ends");
                check_clean_node(8'd0, 32'hF3, "fault B14 rerun");
            end
            if (fcase == 0 || fcase == 15) begin
                // --- B15: corrupted descriptor CRC-8 -> FAULT 0x03 (CSR)
                clear_counters;
                host_load(1'b0, 7'd0, desc_one_mem[0] ^ 128'd1);
                repeat (2) @(posedge clk);
                run_job(8'd0, 2'd0, 32'hF4, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B15: job ends");
                check(fault_info[7:0] == 8'h03 && fault_info[9:8] == 2'd2, "fault B15: cause 0x03 (desc CRC-8 from CSR)");
                soft_reset;
                load_one_node_table;
                wait_quiescent(20000, ok_i);
                clear_counters;
                run_job(8'd0, 2'd0, 32'hF5, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B15 rerun: job ends");
                check_clean_node(8'd0, 32'hF5, "fault B15 rerun");
            end
            if (fcase == 0 || fcase == 16) begin : blk_b16
                // --- B16: unmet dependency dep_a -> FAULT 0x05 (CSR)
                reg [127:0] d_dep;
                clear_counters;
                d_dep = desc_one_mem[0];
                d_dep[93:86] = 8'd0;
                d_dep[7:0]   = crc8_120(d_dep);
                host_load(1'b0, 7'd0, d_dep);
                repeat (2) @(posedge clk);
                run_job(8'd0, 2'd0, 32'hF6, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B16: job ends");
                check(fault_info[7:0] == 8'h05 && fault_info[9:8] == 2'd2, "fault B16: cause 0x05 (unmet dependency from CSR)");
                soft_reset;
                load_one_node_table;
                wait_quiescent(20000, ok_i);
                clear_counters;
                run_job(8'd0, 2'd0, 32'hF7, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B16 rerun: job ends");
                check_clean_node(8'd0, 32'hF7, "fault B16 rerun");
            end
            if (fcase == 0 || fcase == 17) begin
                // --- B17: second JOB_SUBMIT while busy -> FAULT 0x06 (CSR owner violation)
                clear_counters;
                submit_job(8'd0, 2'd0, 32'hF8);
                n_wait_active(JOB_LIMIT);
                submit_job(8'd0, 2'd0, 32'hF9);
                wait_job_end(JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B17: job ends");
                check(fault_info[7:0] == 8'h06 && fault_info[9:8] == 2'd2, "fault B17: cause 0x06 (submit while busy)");
                soft_reset;
                clear_counters;
                run_job(8'd0, 2'd0, 32'hFA, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B17 rerun: job ends");
                check_clean_node(8'd0, 32'hFA, "fault B17 rerun");
            end
            if (fcase == 0 || fcase == 18) begin
                // --- B18: LIF unit fault (state-store reply error on LIF node) -> FAULT 0x0A
                clear_counters;
                for (i = 0; i < NCHAIN; i = i + 1) begin
                    host_load(1'b0, i[6:0], chain_desc[i]);
                    host_load(1'b1, i[6:0], chain_param[i]);
                end
                repeat (4) @(posedge clk);
                apb_write(12'h054, NCHAIN);
                apb_write(12'h004, 32'h0000_0001);
                wait_quiescent(20000, ok_i);
                submit_job(8'd6, 2'd0, 32'hFB);
                k = 0;
                while ((u_dut.u_lif.state_q != 4'd4) && (u_dut.u_lif.state_q != 4'd5) &&
                       (fault_info == 15'd0) && (k < JOB_LIMIT)) begin
                    @(posedge clk);
                    k = k + 1;
                end
                check((k < JOB_LIMIT) && (fault_info == 15'd0), "fault B18: u_lif reached ST_ND_CTX/ST_ST_BEGIN");
                force u_dut.u_lif.st_cmd_reply_error_w = 3'd1;
                k = 0;
                while (busy && (k < 20000)) begin @(posedge clk); k = k + 1; end
                release u_dut.u_lif.st_cmd_reply_error_w;
                check(k < 20000, "fault B18: job ends");
                check_engine_fault(8'h0A, "fault B18 (LIF fault)");
                soft_reset;
                load_one_node_table;
                wait_quiescent(20000, ok_i);
                clear_counters;
                run_job(8'd0, 2'd0, 32'hFC, JOB_LIMIT, done_flag);
                check(done_flag == 1, "fault B18 rerun: job ends");
                check_clean_node(8'd0, 32'hFC, "fault B18 rerun");
            end
            $display("SCEN fault: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    task scen_chain;
        reg [83:0] exp_done;
        reg [31:0] pn;
        integer exp_cmds;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN chain: mixed NULL/CONV chain");
            do_reset;
            clear_counters;
            check(chain_n_mem[0] == NCHAIN, "chain: vector length");
            for (i = 0; i < NCHAIN; i = i + 1) begin
                host_load(1'b0, i[6:0], chain_desc[i]);
                host_load(1'b1, i[6:0], chain_param[i]);
            end
            repeat (5) @(posedge clk);
            apb_write(12'h054, NCHAIN);
            apb_write(12'h004, 32'h0000_0001);
            wait_quiescent(20000, ok_i);
            check(ok_i == 1, "chain: source pool preload completes");
            check_preload("chain");
            run_job(8'd0, 2'd0, 32'hE1, JOB_LIMIT, done_flag);
            check(done_flag == 1, "chain: job finishes before the timeout");
            $display("INFO chain: fault_info=%h cur_node=%0d score_done=%h nodes_done=%0d nx_idle=%0d op=%0d",
                     fault_info, cur_node, score_done[15:0], node_done_cnt, u_dut.nx_idle, u_dut.u_nx.op_q);
            exp_done = 84'd0;
            for (i = 0; i < NCHAIN; i = i + 1) exp_done[i] = 1'b1;
            check(score_done == exp_done, "chain: scoreboard done = the ten table positions");
            check(fault_info == 15'd0 && score_fault == 84'd0, "chain: no fault");
            check(node_done_cnt == NCHAIN, "chain: node count");
            check(conv_done_cnt == 4 && null_done_cnt == 6, "chain: 4 conv + 6 NULL nodes");
            // WP8: one tile controller command per (tile, group) of every conv-like node, not one per node
            exp_cmds = 0;
            for (i = 0; i < NCHAIN; i = i + 1)
                if ((chain_desc[i][111:108] == 4'd0) || (chain_desc[i][111:108] == 4'd5) ||
                    (chain_desc[i][111:108] == 4'd6))
                    exp_cmds = exp_cmds + chain_desc[i][25:16] * chain_desc[i][29:26];
            check(tc_done_cnt == exp_cmds, "chain: one tile controller command per tile/group of the conv nodes");
            check(drain_bad == 0 && pop_after_done_bad == 0, "chain: drained values and pixel counts");
            // node order: ADD STEM UP2X DW MEAN36 MEAN2 LIF STEM ADD DW(2x1)
            check(done_ops[0] == 8'd1 && done_ops[1] == 8'd0 && done_ops[2] == 8'd4 &&
                  done_ops[3] == 8'd0 && done_ops[4] == 8'd3 && done_ops[5] == 8'd3 &&
                  done_ops[6] == 8'd2 && done_ops[7] == 8'd0 && done_ops[8] == 8'd1 &&
                  done_ops[9] == 8'd0,
                  "chain: op order of the executed nodes");
            check(done_nodes[1] == 8'd0 && done_nodes[3] == 8'd1 && done_nodes[7] == 8'd0 && done_nodes[9] == 8'd75,
                  "chain: conv nodes fetched the right records (0, 1, 0, 75)");
            check(dw_asym_seen >= 1, "chain: an asymmetric-stride DW command reached the source hub");
            check(dw_flag_bad == 0, "chain: dw_sh2/dw_sw2 at the source hub equal cmd[1894]/cmd[1895]");
            check(u_dut.nx_idle && u_dut.par_setup_ready && u_dut.u_tc.phase_q == 5'd0,
                  "chain: node executor, parent and tile controller idle");
            check(u_dut.wb_state == 3'd0 && !u_dut.wb_owned && u_dut.os_owner_bank_phase == 2'd0,
                  "chain: weight bank and output store released");
            // WP8: conv nodes write their S8 tensors to the tensor heap; no output-ring write without HEADs
            check(wr_ring_count == 0, "chain: no output-ring write without HEAD nodes");
            // every non-conv executor received exactly its input length (two ADD nodes: counters restart per node).
            // WP8: the canonical NULL kernels are gone; the counters now count u_nc accepted input beats.
            $display("INFO chain beats: add=%0d up=%0d m6=%0d m2=%0d lif=%0d", add_beats, up_beats, m6_beats, m2_beats, lif_beats);
            check(add_beats == 5760, "chain: ADD executor input beats (2 nodes x 2 x 1440)");
            check(up_beats  == 360,  "chain: UP2X executor input beats (11520 B / 32)");
            check(m6_beats  == 108,  "chain: MEAN36 input beats (96x6x6 = 3456 B / 32)");
            check(m2_beats  == 320,  "chain: MEAN2 input beats (10x30 + 20)");
            check(lif_beats == 1932, "chain: LIF input beats (12 cfg + 1920 data)");
            // R-EX-10: every node id of the chain has a per-node cycle report that equals the measurement
            // (nodes 11 and 0 ran twice: PERF_DATA holds the last run)
            check_perf(8'd11, "chain node 11 (ADD)");
            check_perf(8'd0,  "chain node 0 (STEM)");
            check_perf(8'd31, "chain node 31 (UP2X)");
            check_perf(8'd1,  "chain node 1 (DW)");
            check_perf(8'd58, "chain node 58 (MEAN36)");
            check_perf(8'd81, "chain node 81 (MEAN2)");
            check_perf(8'd9,  "chain node 9 (LIF)");
            check_perf(8'd75, "chain node 75 (DW 2x1)");
            apb_write(12'h098, 32'd2);                 // node 2 never ran in this chain: reads 0
            apb_read(12'h09C, pn);
            check(pn == 32'd0, "chain: PERF_DATA of a node that never ran is 0");
            $display("SCEN chain: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    task scen_head0;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN head0: node 0 forced to HEAD (descriptor op = 6, HEAD META bundle)");
            do_reset;
            clear_counters;
            head0_sel = 1'b1;
            // WP8: descriptor op overlay (old stimulus: record META op overlay, read by the skeleton top)
            host_load(1'b0, 7'd0, desc_with_op(desc_one_mem[0], 4'd6));
            host_load(1'b1, 7'd0, param_mem[0]);
            apb_write(12'h054, 32'd1);
            apb_write(12'h004, 32'h0000_0001);
            wait_quiescent(20000, ok_i);
            check(ok_i == 1, "head0: source pool preload completes");
            run_job(8'd0, 2'd0, 32'hF1, JOB_LIMIT, done_flag);
            check(done_flag == 1, "head0: job finishes before the timeout");
            check_clean_node(8'd0, 32'hF1, "head0");
            check(score_done == 84'd1, "head0: node 0 done");
            // WP8: one head commit per (tile, group) command of the HEAD node
            check(head_count == {18'd0, desc_one_mem[0][25:16]} * {26'd0, desc_one_mem[0][29:26]},
                  "head0: head_count counts the per-command drain commits");
            check(exp_head_mem[0][95:64] == 32'd6144, "head0: vector sanity: 128 px x 12 lanes x 4 B");
            check_head_record(0, "head0");
            $display("SCEN head0: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    // ---------------------------------------------------------------- R-EX-09 / CR-P0-11 compensation test
    localparam integer NSRC = 16;     // 0..12: the source nets; 13..15: collector inputs (coherence + cf_lif)
    task force_src(input integer idx, input v);
        begin
            case (idx)
                0:  if (v) force u_dut.hub_fault = 1'b1;              else release u_dut.hub_fault;
                1:  if (v) force u_dut.par_fault = 1'b1;              else release u_dut.par_fault;
                2:  if (v) force u_dut.os_fault = 1'b1;               else release u_dut.os_fault;
                3:  if (v) force u_dut.tc_obs_W = 1'b1;               else release u_dut.tc_obs_W;
                4:  if (v) force u_dut.tc_obs_O = 1'b1;               else release u_dut.tc_obs_O;
                5:  if (v) force u_dut.nd_rq_fault = 1'b1;            else release u_dut.nd_rq_fault;
                6:  if (v) force u_dut.nd_rq_coh_fault = 1'b1;        else release u_dut.nd_rq_coh_fault;
                7:  if (v) force u_dut.nd_mac_coherence_fault = 1'b1; else release u_dut.nd_mac_coherence_fault;
                8:  if (v) force u_dut.nd_owner_obs_W = 1'b1;         else release u_dut.nd_owner_obs_W;
                9:  if (v) force u_dut.nd_owner_obs_O = 1'b1;         else release u_dut.nd_owner_obs_O;
                10: if (v) force u_dut.nd_rq_obs_W = 1'b1;            else release u_dut.nd_rq_obs_W;
                11: if (v) force u_dut.nd_rq_obs_O = 1'b1;            else release u_dut.nd_rq_obs_O;
                12: if (v) force u_dut.rl_fault = 1'b1;               else release u_dut.rl_fault;
                13: if (v) force u_dut.cf_nd_rq_coh = 1'b1;           else release u_dut.cf_nd_rq_coh;
                14: if (v) force u_dut.cf_nd_mac_coh = 1'b1;          else release u_dut.cf_nd_mac_coh;
                15: if (v) force u_dut.cf_lif = 1'b1;                 else release u_dut.cf_lif;
                default: ;
            endcase
        end
    endtask

    task scen_faults;
        integer sidx, lat;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN faults: every sub-block fault source forced while a node is in flight (R-EX-09, CR-P0-11)");
            do_reset;
            clear_counters;
            load_one_node_table;
            wait_quiescent(20000, ok_i);
            for (sidx = 0; sidx < NSRC; sidx = sidx + 1) if (srconly < 0 || srconly == sidx) begin
                submit_job(8'd0, 2'd0, 32'hE0 + sidx);
                n_wait_active(JOB_LIMIT);
                force_src(sidx, 1'b1);
                lat = 0;
                while (fault_info[7:0] == 8'h00 && lat < 40) begin @(posedge clk); lat = lat + 1; end
                repeat (2) @(posedge clk);
                force_src(sidx, 1'b0);
                k = 0;
                while (busy && k < 20000) begin @(posedge clk); k = k + 1; end
                check(k < 20000, $sformatf("faults: source %0d: job ends", sidx));
                check(lat <= 8, $sformatf("faults: source %0d: FAULT_INFO latched within 8 cycles of the source (%0d)", sidx, lat));
                check_engine_fault(8'h09, $sformatf("faults: source %0d", sidx));
                check(score_fault[0] == 1'b1 && score_done == 84'd0, $sformatf("faults: source %0d: node 0 faulted, not done", sidx));
                soft_reset;
            end
            // after the last recovery the engine still runs the node
            clear_counters;
            run_job(8'd0, 2'd0, 32'hEF, JOB_LIMIT, done_flag);
            check(done_flag == 1, "faults: clean re-run ends");
            check_clean_node(8'd0, 32'hEF, "faults clean re-run");
            $display("SCEN faults: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    task scen_wb;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN wb: weight bank / output store reply error paths (forced replies)");
            do_reset;
            clear_counters;
            load_one_node_table;
            wait_quiescent(20000, ok_i);
            // load_done error.  old stimulus: wait ST_WDATA and force wb_load_done_error until ST_WDONE.
            // new: force while the weight loader streams, then wait for the reported fault.
            submit_job(8'd0, 2'd0, 32'hC0);
            n_wait_wload(JOB_LIMIT);
            force u_dut.wb_load_done_error = 4'd1;
            n_wait_fault_info(60000, ok_i);
            repeat (3) @(posedge clk);
            release u_dut.wb_load_done_error;
            k = 0; while (busy && k < 20000) begin @(posedge clk); k = k + 1; end
            check(ok_i == 1, "wb: load_done error: fault reported");
            check(k < 20000, "wb: load_done error: job ends");
            check_engine_fault(8'h09, "wb: load_done error");
            soft_reset;
            // command response error.  old stimulus: wait ST_WCMD.  new: wait the weight loader's S_CMD.
            submit_job(8'd0, 2'd0, 32'hC1);
            k = 0; while (u_dut.u_wl.state_q != WL_S_CMD && k < JOB_LIMIT) begin @(posedge clk); k = k + 1; end
            check(k < JOB_LIMIT, "wb: bank command issued");
            force u_dut.wb_cmd_rsp_error = 4'd1;
            n_wait_fault_info(60000, ok_i);
            repeat (3) @(posedge clk);
            release u_dut.wb_cmd_rsp_error;
            k = 0; while (busy && k < 20000) begin @(posedge clk); k = k + 1; end
            check(ok_i == 1, "wb: bank command error: fault reported");
            check(k < 20000, "wb: bank command error: job ends");
            check_engine_fault(8'h09, "wb: bank command error");
            soft_reset;
            // output store control reply of the wrong op.  old stimulus: wait ST_OSC.  new: wait the
            // node_exec store-control reply window (oc_q == OC_RSP).  The new node_exec reports an
            // unexpected store reply as its internal cause 0x0B (S3.3 fault map), not the canonical 0x09.
            submit_job(8'd0, 2'd0, 32'hC2);
            n_wait_osctl(JOB_LIMIT);
            force u_dut.os_ctl_rsp_op = 3'd6;
            n_wait_fault_info(60000, ok_i);
            repeat (3) @(posedge clk);
            release u_dut.os_ctl_rsp_op;
            k = 0; while (busy && k < 20000) begin @(posedge clk); k = k + 1; end
            check(ok_i == 1, "wb: store reply op mismatch: fault reported");
            check(k < 20000, "wb: store reply op mismatch: job ends");
            check_engine_fault(8'h0B, "wb: store reply op mismatch (internal 0x0B)");
            soft_reset;
            clear_counters;
            run_job(8'd0, 2'd0, 32'hC3, JOB_LIMIT, done_flag);
            check(done_flag == 1, "wb: clean re-run ends");
            check_clean_node(8'd0, 32'hC3, "wb clean re-run");
            $display("SCEN wb: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    task scen_idle;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN idle: faults that find no node in flight (review E-03)");
            do_reset;
            clear_counters;
            load_one_node_table;
            wait_quiescent(20000, ok_i);
            run_job(8'd0, 2'd0, 32'hA3, JOB_LIMIT, done_flag);
            check(done_flag == 1 && fault_info == 15'd0, "idle: first job completes");
            check(u_dut.nx_idle == 1'b1 && quiescent == 1'b1, "idle: engine idle");
            apb_read(12'h00C, r1);
            check(r1[3] == 1'b0, "idle: IRQ_STATUS.DMA_ERROR clear before the stray error");
            // (a) a stray SoC DMA error event while idle: reported as the DMA error interrupt only.
            // WP8: the old stimulus pulsed the write master's mem_wr_rsp_error.  In the new top that net
            // feeds the fault collector (it latches guard_any_q and would block/fault the next node),
            // while CSR IRQ_STATUS.DMA_ERROR is driven by the real SoC event input ext_dma_error.
            // Rebuilt on that interface, every assertion of the scenario is kept.
            @(posedge clk); #1 ext_dma_error = 1'b1;
            @(posedge clk); #1 ext_dma_error = 1'b0;
            repeat (6) @(posedge clk);
            check(u_dut.nx_idle == 1'b1 && quiescent == 1'b1, "idle: a stray DMA error does not wedge the engine");
            check(u_dut.node_fault_w == 1'b0 && fault_info == 15'd0, "idle: no node fault and no FAULT_INFO for a stray DMA error");
            apb_read(12'h00C, r1);
            check(r1[3] == 1'b1, "idle: the stray DMA error is IRQ_STATUS.DMA_ERROR");
            check(plic_irq[3] == 1'b1, "idle: plic_irq[3] raised");
            apb_write(12'h00C, 32'h0000_0008);          // W1C
            apb_read(12'h00C, r1);
            check(r1[3] == 1'b0, "idle: IRQ_STATUS.DMA_ERROR cleared by W1C");
            clear_counters;
            run_job(8'd0, 2'd0, 32'hA4, JOB_LIMIT, done_flag);
            check(done_flag == 1, "idle: the next job ends");
            check_clean_node(8'd0, 32'hA4, "idle next job");
            // (b) a sticky sub-block fault that rises while idle stays high and faults the next node at its start
            force u_dut.od_fault = 1'b1;
            repeat (5) @(posedge clk);
            check(u_dut.nx_idle == 1'b1 && fault_info == 15'd0 && u_dut.node_fault_w == 1'b0,
                  "idle: a sticky fault while idle does not wedge the idle engine");
            clear_counters;
            run_job(8'd0, 2'd0, 32'hA5, JOB_LIMIT, done_flag);
            check(done_flag == 1, "idle: the job that finds the sticky fault ends");
            check_engine_fault(8'h08, "idle sticky drain fault");
            check(score_fault[0] == 1'b1 && score_done[0] == 1'b0, "idle: the node that started with the sticky fault is faulted");
            release u_dut.od_fault;
            soft_reset;
            clear_counters;
            run_job(8'd0, 2'd0, 32'hA6, JOB_LIMIT, done_flag);
            check(done_flag == 1, "idle: re-run after SOFT_RESET ends");
            check_clean_node(8'd0, 32'hA6, "idle re-run");
            $display("SCEN idle: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    task scen_blind;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN blind: mem_wr_rsp_done stuck high must not blind the watchdogs (review E-04)");
            do_reset;
            clear_counters;
            load_one_node_table;
            wait_quiescent(20000, ok_i);
            rsp_stuck = 1'b1;
            submit_job(8'd0, 2'd0, 32'hA7);
            // WP8: the old stimulus froze the bank load handshake (caught by the weight loader's own
            // BANK_TIMEOUT now).  The point of the scenario is that a hung job must still be caught by a
            // watchdog while mem_wr_rsp_done is stuck high: hold a handshake with no local timeout.
            n_wait_active(JOB_LIMIT);
            force u_dut.tw_done_valid = 1'b0;
            wait_job_end(30000, done_flag);
            release u_dut.tw_done_valid;
            check(done_flag == 1, "blind: a hung job ends by a watchdog although mem_wr_rsp_done is stuck high");
            check(fault_info[7:0] == 8'h04 && fault_info[9:8] == 2'd2, "blind: cause 0x04 from the CSR watchdog");
            rsp_stuck = 1'b0;
            soft_reset;
            clear_counters;
            run_job(8'd0, 2'd0, 32'hA8, JOB_LIMIT, done_flag);
            check(done_flag == 1, "blind: re-run ends");
            check_clean_node(8'd0, 32'hA8, "blind re-run");
            // a healthy job also completes with the line stuck high
            rsp_stuck = 1'b1;
            clear_counters;
            run_job(8'd0, 2'd0, 32'hA9, JOB_LIMIT, done_flag);
            check(done_flag == 1, "blind: a healthy job completes with mem_wr_rsp_done stuck high");
            check_clean_node(8'd0, 32'hA9, "blind stuck-high job");
            rsp_stuck = 1'b0;
            $display("SCEN blind: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    task scen_stall;
        integer kk;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN stall: handshakes frozen in other states end in a fault, never a hang");
            do_reset;
            clear_counters;
            load_one_node_table;
            wait_quiescent(20000, ok_i);
            // s1: tile controller weight read frozen (old state ST_RUN -> a node in flight with a
            // tile controller command)
            submit_job(8'd0, 2'd0, 32'hC1);
            n_wait_active(JOB_LIMIT);
            n_wait_tc(JOB_LIMIT);
            force u_dut.wb_rd_ready = 1'b0;
            kk = 0; while (busy && kk < 30000) begin @(posedge clk); kk = kk + 1; end
            release u_dut.wb_rd_ready;
            $display("INFO stall s1 (node in flight, weight rd_ready frozen): ended=%0d after %0d cycles fault_info=%h nx_act=%0d",
                     (kk < 30000), kk, fault_info, u_dut.u_nx.act_q);
            check(kk < 30000 && (fault_info[7:0] == 8'h04 || fault_info[7:0] == 8'h09), "stall s1: tile controller stalled -> a fault (watchdog or canonical observation)");
            soft_reset;
            // s2: output store drain request frozen (old state ST_DRAIN -> the tensor-writer drain).
            // old probe u_dut.os_drain_ready -> u_dut.tw_drain_ready (same store drain_ready net).
            submit_job(8'd0, 2'd0, 32'hC2);
            n_wait_drain(JOB_LIMIT);
            force u_dut.tw_drain_ready = 1'b0;
            kk = 0; while (busy && kk < 30000) begin @(posedge clk); kk = kk + 1; end
            release u_dut.tw_drain_ready;
            $display("INFO stall s2 (drain in flight, store drain_ready frozen): ended=%0d after %0d cycles fault_info=%h nx_act=%0d",
                     (kk < 30000), kk, fault_info, u_dut.u_nx.act_q);
            check(kk < 30000 && (fault_info[7:0] == 8'h04 || fault_info[7:0] == 8'h09), "stall s2: drain stalled -> a fault (watchdog or canonical observation)");
            soft_reset;
            // s3: DDR write channel frozen while a head record is written
            head0_sel = 1'b1;
            submit_job(8'd0, 2'd0, 32'hC3);
            n_wait_ddr_write(JOB_LIMIT);
            force mem_wr_ready = 1'b0;
            kk = 0; while (busy && kk < 30000) begin @(posedge clk); kk = kk + 1; end
            release mem_wr_ready;
            $display("INFO stall s3 (head write, DDR write ready frozen): ended=%0d after %0d cycles fault_info=%h nx_act=%0d",
                     (kk < 30000), kk, fault_info, u_dut.u_nx.act_q);
            // WP8: the old engine watchdog (0x04) is gone; the head writer has its own DMA_TIMEOUT and
            // reports the more specific DMA cause 0x07.  The scenario still asserts "a fault, no hang".
            check(kk < 30000 && fault_info[7:0] == 8'h07, "stall s3: DDR write stalled -> DMA fault 0x07");
            head0_sel = 1'b0;
            soft_reset;
            clear_counters;
            run_job(8'd0, 2'd0, 32'hC4, JOB_LIMIT, done_flag);
            check(done_flag == 1, "stall: re-run ends");
            check_clean_node(8'd0, 32'hC4, "stall re-run");
            $display("SCEN stall: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    // one real HEAD node through the engine and its head record
    task scen_headn(input integer node, input [1:0] model, input string name);
        integer nheads;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN %0s: the real HEAD node %0d (model %0d, S32)", name, node, model);
            do_reset;
            clear_counters;
            case (node)
                46: begin load_table1(n46_desc[0], n46_param[0]);
                          nheads = {22'd0, n46_desc[0][25:16]} * {26'd0, n46_desc[0][29:26]}; end
                default: begin load_table1(n59_desc[0], n59_param[0]);
                               nheads = {22'd0, n59_desc[0][25:16]} * {26'd0, n59_desc[0][29:26]}; end
            endcase
            wait_quiescent(20000, ok_i);
            check(ok_i == 1, {name, ": source pool preload completes"});
            run_job(8'd0, model, 32'hF3 + node, JOB_LIMIT, done_flag);
            $display("INFO %0s: fault_info=%h busy=%b nx_idle=%b act=%b node=%0d op=%0d r_q=%0d ws_q=%0d x_q=%0d chk=%b tmpl=%b tc_obs=%0d tc_phase=%0d tw_fault=%b tw_code=%h",
                     name, fault_info, busy, u_dut.nx_idle, u_dut.u_nx.act_q, u_dut.u_nx.node_q,
                     u_dut.u_nx.op_q, u_dut.u_nx.r_q, u_dut.u_nx.ws_q, u_dut.u_nx.x_q, u_dut.u_nx.chk_ok_q,
                     u_dut.u_nx.tmpl_ok_q, tc_obs_code_cap, u_dut.u_tc.phase_q, u_dut.tw_fault_w, u_dut.tw_fault_code_w);
            check(done_flag == 1, {name, ": job finishes"});
            check_clean_node(8'd0, 32'hF3 + node, name);
            check(score_done[0] == 1'b1, {name, ": node done"});
            // WP8: one head commit per (tile, group) command of the HEAD node
            check(head_count == nheads[7:0], {name, ": one head committed per tile/group command"});
            check(exp_head_mem[node][127:120] == 8'd1, {name, ": vector sanity: S32 head"});
            check_head_record(node, name);
            check_perf(node[7:0], name);
            $display("SCEN %0s: checks=%0d errors=%0d cycles=%0d", name, checks - c0, errors - e0, total_cycles);
        end
    endtask

    // one real DENSE / SPIKE node through the engine
    task scen_dense(input integer node, input string name);
        integer ncmds;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN %0s: the real node %0d through the engine", name, node);
            do_reset;
            clear_counters;
            case (node)
                2: begin load_table1(n02_desc[0], n02_param[0]);
                         ncmds = {22'd0, n02_desc[0][25:16]} * {26'd0, n02_desc[0][29:26]}; end
                default: begin load_table1(n10_desc[0], n10_param[0]);
                               ncmds = {22'd0, n10_desc[0][25:16]} * {26'd0, n10_desc[0][29:26]}; end
            endcase
            wait_quiescent(20000, ok_i);
            check(ok_i == 1, {name, ": source pool preload completes"});
            run_job(8'd0, 2'd0, 32'hD5, JOB_LIMIT, done_flag);
            check(done_flag == 1, {name, ": job finishes before the timeout"});
            check_clean_node(8'd0, 32'hD5, name);
            check(score_done == 84'd1, {name, ": node done"});
            check(tc_done_cnt == ncmds, {name, ": one tile controller command per tile/group"});
            check(u_dut.u_nx.node_q == node[7:0], {name, ": the engine fetched the record of the node"});
            check_perf(node[7:0], name);
            $display("SCEN %0s: checks=%0d errors=%0d cycles=%0d", name, checks - c0, errors - e0, total_cycles);
        end
    endtask

    // a node with a weight load longer than the CSR watchdog: the stream must complete because every accepted
    // word is progress (mutant N14 reduced the progress events to FSM transitions)
    task scen_longw;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN longw: the real node 80, 88-row weight load = 4,224 words (> the 4,096-cycle CSR watchdog)");
            do_reset;
            clear_counters;
            load_table1(n80_desc[0], n80_param[0]);
            wait_quiescent(20000, ok_i);
            check(ok_i == 1, "longw: source pool preload completes");
            run_job(8'd0, 2'd0, 32'hD7, JOB_LIMIT, done_flag);
            check(done_flag == 1, "longw: job finishes before the timeout");
            // old probe u_dut.wt_words_w -> the weight loader's programmed word count (48 x rows)
            check(u_dut.u_wl.words_q == 16'd4224, "longw: the node loads 88 rows x 48 words = 4224 weight words");
            check_clean_node(8'd0, 32'hD7, "longw");
            check(score_done == 84'd1, "longw: node done, the CSR watchdog did not fire during the weight stream");
            check(u_dut.u_nx.node_q == 8'd80, "longw: the engine fetched the record of node 80");
            check(perf_exp[80] > 4224, "longw: the node ran longer than its weight stream and the CSR watchdog");
            check_perf(8'd80, "longw");
            $display("SCEN longw: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    task scen_drain;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN drain: pixel/lane varying output store data, raster drain order");
            do_reset;
            clear_counters;
            load_one_node_table;
            wait_quiescent(20000, ok_i);
            rev_pop_cnt = 0; rev_pat_bad = 0; rev_pat_en = 1'b1;
            run_job(8'd0, 2'd0, 32'hA1, JOB_LIMIT, done_flag);
            rev_pat_en = 1'b0;
            check(done_flag == 1, "drain: job finishes");
            check(fault_info == 15'd0, "drain: no fault");
            // WP8: the whole node is drained (H x W x G = 480 commands x 128 pixels), not the single
            // skeleton template command (old check: 128 pixels)
            check(rev_pop_cnt == exp_node_pops(8'd0), "drain: H x W x G pixels drained");
            check(rev_pat_bad == 0, "drain: every drained pixel carries its own lane pattern, in raster order");
            $display("SCEN drain: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    task scen_headpat;
        integer nwr, bj, wj, pj, lj;
        reg [31:0] w32r;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN headpat: forced-HEAD node 0 with pixel/lane varying data");
            do_reset;
            clear_counters;
            head0_sel = 1'b1;
            // WP8: descriptor op overlay, HEAD META bundle (see scen_head0)
            host_load(1'b0, 7'd0, desc_with_op(desc_one_mem[0], 4'd6));
            host_load(1'b1, 7'd0, param_mem[0]);
            apb_write(12'h054, 32'd1);
            apb_write(12'h004, 32'h0000_0001);
            wait_quiescent(20000, ok_i);
            rev_pop_cnt = 0; rev_pat_bad = 0; rev_pat_en = 1'b1;
            run_job(8'd0, 2'd0, 32'hF2, JOB_LIMIT, done_flag);
            rev_pat_en = 1'b0;
            check(done_flag == 1, "headpat: job finishes");
            check(fault_info == 15'd0, "headpat: no fault");
            check(rev_pop_cnt == exp_node_pops(8'd0) && rev_pat_bad == 0,
                  "headpat: drain pops carry the pixel pattern in raster order");
            nwr = 0;
            for (bj = 0; bj < 192; bj = bj + 1)
                for (wj = 0; wj < 8; wj = wj + 1) begin
                    pj = nwr / 12; lj = nwr % 12;
                    // WP8: the first committed head's payload (commit-ordered capture; old probe ring_mem[bj+1])
                    w32r = cap_data[bj][32*wj +: 32];
                    if (w32r !== pat_word(pj, lj)) begin
                        if (rev_pat_bad == 0)
                            $display("HEAD PATTERN MISMATCH word=%0d (pixel %0d lane %0d) got=%h exp=%h", nwr, pj, lj, w32r, pat_word(pj, lj));
                        rev_pat_bad = rev_pat_bad + 1;
                    end
                    nwr = nwr + 1;
                end
            check(rev_pat_bad == 0, "headpat: the head payload words equal the pixel/lane pattern in pixel-major order");
            $display("SCEN headpat: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    task scen_midreset;
        integer cs;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN midreset: CTRL.SOFT_RESET in the middle of a healthy job (VI-10: reset mid-job, then a correct re-run)");
            do_reset;
            clear_counters;
            load_one_node_table;
            wait_quiescent(20000, ok_i);
            for (cs = 0; cs < 4; cs = cs + 1) begin
                head0_sel = (cs == 3);
                // WP8: the skeleton top took the op from the record META; node_exec takes it from the
                // descriptor, so case 3 (HEAD) overlays the descriptor op as well as the META bundle.
                host_load(1'b0, 7'd0, (cs == 3) ? desc_with_op(desc_one_mem[0], 4'd6) : desc_one_mem[0]);
                repeat (4) @(posedge clk);
                submit_job(8'd0, 2'd0, 32'hB0 + cs);
                case (cs)
                    0: n_wait_wload(JOB_LIMIT);           // old ST_WDATA: weight stream
                    1: begin n_wait_active(JOB_LIMIT); n_wait_tc(JOB_LIMIT); end   // old ST_RUN: tile controller command
                    2: n_wait_drain(JOB_LIMIT);           // old ST_DRAIN: drain (non-head)
                    default: n_wait_drain(JOB_LIMIT);     // old ST_DRAIN: drain (head record being written)
                endcase
                repeat (40) @(posedge clk);
                apb_write(12'h004, 32'h0000_0003);
                repeat (8) @(posedge clk);
                wait_quiescent(20000, ok_i);
                check(ok_i == 1, $sformatf("midreset case %0d: engine idle after the mid-job SOFT_RESET", cs));
                check(fault_info == 15'd0 && score_done == 84'd0 && busy == 1'b0, $sformatf("midreset case %0d: CSR clean after the mid-job SOFT_RESET", cs));
                clear_counters;
                run_job(8'd0, 2'd0, 32'hB8 + cs, JOB_LIMIT, done_flag);
                check(done_flag == 1, $sformatf("midreset case %0d: re-run ends", cs));
                check_clean_node(8'd0, 32'hB8 + cs, $sformatf("midreset case %0d re-run", cs));
                if (cs == 3) check(head_count >= 8'd1, "midreset case 3: head committed by the re-run");
            end
            head0_sel = 1'b0;
            $display("SCEN midreset: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    task scen_early;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN early: JOB_SUBMIT while the source pools are still being preloaded (power-up and after SOFT_RESET)");
            do_reset;
            clear_counters;
            load_one_node_table;                       // no wait_quiescent: the preload is still running
            check(quiescent == 1'b0, "early: the preload is still running at submit time");
            run_job(8'd0, 2'd0, 32'hE5, JOB_LIMIT, done_flag);
            check(done_flag == 1, "early: job submitted during the power-up preload ends");
            check_clean_node(8'd0, 32'hE5, "early power-up");
            apb_write(12'h004, 32'h0000_0003);         // SOFT_RESET, then submit at once
            repeat (2) @(posedge clk);
            apb_write(12'h004, 32'h0000_0001);
            clear_counters;
            run_job(8'd0, 2'd0, 32'hE6, JOB_LIMIT, done_flag);
            check(done_flag == 1, "early: job submitted during the post-SOFT_RESET preload ends");
            check_clean_node(8'd0, 32'hE6, "early after SOFT_RESET");
            $display("SCEN early: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    task scen_gate;
        reg [83:0] exp_done;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN gate: the sequencer holds back the dispatch (weight reload pending) while the engine waits in S_DISP");
            do_reset;
            clear_counters;
            for (i = 0; i < NCHAIN; i = i + 1) begin
                host_load(1'b0, i[6:0], chain_desc[i]);
                host_load(1'b1, i[6:0], chain_param[i]);
            end
            repeat (5) @(posedge clk);
            apb_write(12'h054, NCHAIN);
            apb_write(12'h004, 32'h0000_0001);
            wait_quiescent(20000, ok_i);
            // WP8: the weight-reload echo register (u_dut.wload_done_r) moved into node_exec; the
            // sequencer now waits on u_dut.wload_done_w (node_exec -> sequencer).  Hold it low.
            force u_dut.wload_done_w = 1'b0;               // the weight-reload echo is late: layer_mismatch stays 1
            submit_job(8'd0, 2'd0, 32'hE7);
            repeat (400) @(posedge clk);
            // old probe u_dut.state_q == ST_DISP -> the sequencer holds a pending dispatch and the node
            // executor has not latched it
            check(u_dut.disp_valid == 1'b1 && u_dut.nx_idle == 1'b1,
                  "gate: the engine keeps waiting in dispatch until the CSR takes it");
            check(u_dut.disp_valid == 1'b1 && node_done_cnt == 0, "gate: dispatch pending and no node executed before the CSR accepted it");
            force u_dut.wload_done_w = 1'b1;               // the echo arrives
            repeat (2) @(posedge clk);
            release u_dut.wload_done_w;
            k = 0;
            while (busy && k < 300000) begin @(posedge clk); k = k + 1; end
            check(k < 300000, "gate: the job ends after the echo");
            exp_done = 84'd0;
            for (i = 0; i < NCHAIN; i = i + 1) exp_done[i] = 1'b1;
            check(fault_info == 15'd0 && score_done == exp_done, "gate: the whole chain completes after the held-back dispatch");
            check(node_done_cnt == NCHAIN, "gate: every node ran exactly once");
            $display("SCEN gate: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    // the real 84-node program: one job per model; every node must complete
    task scen_full84;
        reg [83:0] done_all;
        integer m, start_node, stalled;
        integer exp_cmds, exp_heads;
        reg [7:0] cn;
        reg [31:0] jcyc;
        begin
            e0 = errors; c0 = checks;
            $display("SCEN full84: the 84-node program (four model jobs)");
            do_reset;
            clear_counters;
            for (i = 0; i < 84; i = i + 1) begin
                host_load(1'b0, i[6:0], desc_mem[i]);
                host_load(1'b1, i[6:0], param_mem[i]);
            end
            repeat (5) @(posedge clk);
            check(&desc_written, "full84: descriptor bitmap full");
            check(&param_written, "full84: parameter bitmap full");
            check(param_all_valid, "full84: param_all_valid");
            apb_write(12'h004, 32'h0000_0001);
            wait_quiescent(20000, ok_i);
            check(ok_i == 1, "full84: source pool preload completes");
            done_all = 84'd0;
            for (m = 0; m < 4; m = m + 1) begin
                case (m)
                    0: start_node = 0;
                    1: start_node = 47;
                    2: start_node = 60;
                    default: start_node = 72;
                endcase
                run_job(start_node[7:0], m[1:0], 32'h100 + m, JOB_LIMIT, done_flag);
                apb_read(12'h058, rdv);
                cn = rdv[7:0];
                apb_read(12'h020, jcyc);
                done_all = done_all | score_done;
                stalled = (fault_info != 15'd0) || !done_flag;
                if (stalled)
                    $display("FULL84 job%0d model%0d start=%0d: STALL at node %0d (done=%0d nodes) fault_info=%h nx_idle=%0d op=%0d tc_phase=%0d parent{setup_ready=%b plan_valid=%b release_ready=%b}",
                             m, m, start_node, cn, $countones(score_done), fault_info, u_dut.nx_idle,
                             u_dut.u_nx.op_q, u_dut.u_tc.phase_q, u_dut.par_setup_ready, u_dut.par_plan_valid,
                             u_dut.par_release_ready);
                else
                    $display("FULL84 job%0d model%0d start=%0d: completed, %0d nodes done (T x G commands per node, CYCLES=%0d is not a performance figure)",
                             m, m, start_node, $countones(score_done), jcyc);
                check(!stalled, "full84: model job completes without fault");
                if (stalled) soft_reset;
            end
            $display("FULL84 summary: %0d of 84 nodes completed", $countones(done_all));
            check(&done_all, "full84: all 84 nodes done");
            // independent per-node bookkeeping of the whole program
            check(node_done_cnt == 84, "full84: 84 node completions seen by the engine");
            check(conv_done_cnt == 70 && null_done_cnt == 14, "full84: 70 conv-like + 14 NULL nodes");
            // WP8: one tile controller command per (tile, group) of every conv-like node, one head record
            // committed per HEAD command (old skeleton: one command and one head per node)
            exp_cmds = 0;
            exp_heads = 0;
            for (i = 0; i < 84; i = i + 1) begin
                if ((desc_mem[i][111:108] == 4'd0) || (desc_mem[i][111:108] == 4'd5) ||
                    (desc_mem[i][111:108] == 4'd6))
                    exp_cmds = exp_cmds + desc_mem[i][25:16] * desc_mem[i][29:26];
                if (desc_mem[i][111:108] == 4'd6)
                    exp_heads = exp_heads + desc_mem[i][25:16] * desc_mem[i][29:26];
            end
            check(tc_done_cnt == exp_cmds, "full84: one tile controller command per tile/group of the conv-like nodes");
            check(head_count == exp_heads[7:0], "full84: one head record per tile/group of the five HEAD nodes");
            check(drain_bad == 0 && pop_after_done_bad == 0, "full84: drained values (bias requant) and pixel counts of every node");
            check(wr_bad_addr == 0, "full84: all DDR writes inside the output ring or the tensor heap");
            // R-EX-10: every node of the program was measured and PERF_DATA reads back the measurement
            for (i = 0; i < 84; i = i + 1) begin
                apb_write(12'h098, i);
                apb_read(12'h09C, rdv);
                if (perf_seen[i] !== 1'b1 || rdv == 32'd0 || rdv != perf_exp[i]) begin
                    if (errors == e0) $display("PERF MISMATCH node=%0d seen=%b PERF_DATA=%0d measured=%0d", i, perf_seen[i], rdv, perf_exp[i]);
                    errors = errors + 1;
                end
            end
            checks = checks + 1;
            $display("SCEN full84: checks=%0d errors=%0d cycles=%0d", checks - c0, errors - e0, total_cycles);
        end
    endtask

    // final coverage and wiring checks of a whole run
    task final_checks(input integer full_suite);
        begin
            check(x_seen === 1'b0, "no X on busy/fault_info/scoreboard/quiescent in the whole run");
            check(join_bad == 0, "F17: the numeric domain's conv_join_drained is the tile controller's output in every cycle");
            check(quiet_bad == 0, "quiescent is never high while the datapath reset is active or starting");
            check(dp_low_min >= 8, "the datapath reset stays low for at least 8 cycles after power-up and after every CTRL.SOFT_RESET");
            if (join_cmds > 0) check(join_low > 0, "F17: the join certificate was seen low (the wiring check is not vacuous)");
            $display("COV fault sources seen asserted (cycles): hub=%0d par=%0d os=%0d od=%0d tc_obs_W=%0d tc_obs_O=%0d nd_rq=%0d nd_rq_coh=%0d nd_mac_coh=%0d nd_owner_W=%0d nd_owner_O=%0d nd_rq_obs_W=%0d nd_rq_obs_O=%0d rl=%0d wr_rsp_err=%0d | wb_load_done_err=%0d wb_cmd_err_or_op=%0d os_ctl_op_mismatch=%0d | rl kinds dma=%0d timeout=%0d proto=%0d",
                     cov_hub, cov_par, cov_os, cov_od, cov_tcW, cov_tcO, cov_rq, cov_rqcoh, cov_maccoh, cov_oW, cov_oO,
                     cov_rW, cov_rO, cov_rl, cov_rsperr, cov_wbld, cov_wbcmd, cov_osop, cov_rldma, cov_rltmo, cov_rlproto);
            if (full_suite) begin
                check(cov_hub > 0 && cov_par > 0 && cov_os > 0 && cov_od > 0, "coverage: hub, parent, store and drain fault sources asserted");
                check(cov_tcW > 0 && cov_tcO > 0, "coverage: tile controller obs_W and obs_O asserted");
                check(cov_rq > 0 && cov_rqcoh > 0 && cov_maccoh > 0, "coverage: numeric domain rq, rq coherence and mac coherence faults asserted");
                check(cov_oW > 0 && cov_oO > 0 && cov_rW > 0 && cov_rO > 0, "coverage: numeric domain owner/rq obs_W and obs_O asserted");
                check(cov_rl > 0 && cov_rsperr > 0, "coverage: record loader fault and write response error asserted");
                check(cov_wbld > 0 && cov_wbcmd > 0 && cov_osop > 0, "coverage: weight bank load_done/command error and store reply mismatch asserted");
                check(cov_rldma > 0 && cov_rltmo > 0 && cov_rlproto > 0, "coverage: record loader DMA, timeout and protocol kinds asserted");
            end
        end
    endtask

    // ---------------------------------------------------------------- main
    initial begin
        checks = 0; errors = 0;
        stopfail = $test$plusargs("STOPFAIL");
        if (!$value$plusargs("MAXCYC=%d", maxcyc)) maxcyc = MAX_CYCLES;
        cov_hub = 0; cov_par = 0; cov_os = 0; cov_od = 0; cov_tcW = 0; cov_tcO = 0; cov_rq = 0; cov_rqcoh = 0;
        cov_maccoh = 0; cov_oW = 0; cov_oO = 0; cov_rW = 0; cov_rO = 0; cov_rl = 0; cov_rsperr = 0; cov_wbld = 0;
        cov_wbcmd = 0; cov_osop = 0; cov_rltmo = 0; cov_rlproto = 0; cov_rldma = 0;
        join_bad = 0; join_low = 0; join_cmds = 0; quiet_bad = 0; dp_low_cnt = 0; dp_low_min = 1000;
        if (!$value$plusargs("FCASE=%d", fcase)) fcase = 0;
        if (!$value$plusargs("SRCONLY=%d", srconly)) srconly = -1;
        for (ci = 0; ci < 256; ci = ci + 1) begin perf_exp[ci] = 0; perf_seen[ci] = 1'b0; end
        perf_t0 = 0; perf_node_tb = 0; perf_cnt_tb = 32'd0;
        rd_req_count = 0; x_seen = 1'b0;
        psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;
        host_valid = 0; host_is_param = 0; host_index = 0; host_wdata = 0;
        head0_sel = 0; rd_err_arm = 0; rd_corrupt_arm = 0; rd_corrupt_section_arm = 0; rd_proto_arm = 0; rd_hold = 0; wr_rsp_err = 0;
        rsp_stuck = 0; rev_pat_en = 0; rev_pop_cnt = 0; rev_pat_bad = 0;
        ext_dma_done = 0; ext_dma_error = 0; ext_cam_frame = 0; ext_vid_shell = 0; ext_spool_event = 0;
        ring_ack_valid = 0; ring_ack_len = 32'd0;
        cap_cnt = 0; cap_done = 0; nc_op_run = 0; nc_prof_run = 0;
        rst_n = 0;
        clear_counters;
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("FAIL: +VECDIR=<dir> is required (run src/rtl_p10/tools/run_engine_smoke.sh)");
            errors = errors + 1;
            finish_tb;
        end
        load_file("bundle.hex256", 0);
        load_file("bundle_head0.hex256", 1);
        load_file("desc.hex", 2);
        load_file("param.hex", 3);
        load_file("desc_one.hex", 4);
        load_file("chain_desc.hex", 5);
        load_file("chain_param.hex", 6);
        load_file("chain_n.hex", 7);
        load_file("exp_node.hex", 8);
        load_file("exp_rq.hex", 9);
        load_file("exp_head.hex", 10);
        load_file("desc_n02.hex", 11);
        load_file("param_n02.hex", 12);
        load_file("desc_n10.hex", 13);
        load_file("param_n10.hex", 14);
        load_file("desc_n46.hex", 15);
        load_file("param_n46.hex", 16);
        load_file("desc_n59.hex", 17);
        load_file("param_n59.hex", 18);
        load_file("desc_n80.hex", 19);
        load_file("param_n80.hex", 20);
        check(u_dut.CLK_MHZ == 100 && u_dut.RING_SIZE == RING_SIZE && u_dut.RECORD_BASE == RECORD_BASE &&
              u_dut.OUT_RING_BASE == OUT_RING_BASE && u_dut.DMA_TIMEOUT == DMA_TMO && u_dut.DP_RST_STRETCH == 8 &&
              u_dut.ENG_WD_CYCLES == ENG_WD && u_dut.NODE_MAX_CYCLES == NODE_MAX,
              "parameter sanity: the engine parameters the TB relies on (CLK_MHZ, RING_SIZE, RECORD_BASE, OUT_RING_BASE, DMA_TIMEOUT, DP_RST_STRETCH, ENG_WD_CYCLES, NODE_MAX_CYCLES)");
        // F22: the active typed store instantiates a 32-bit single-port vendor
        // RAM. INIT_RAM_00 is absent from the lightweight lint-only model.
        check(u_dut.u_os.g_no_raw_sdpb.g_sdpb_pair[0].g_exclusive.u_pair_sp.INIT_RAM_00 === 256'd0,
              "active vendor SP model (prim_sim.v) in use");
        check(bundle_beats[0][31:0] == 32'h5230_3150, "vector sanity: record bundle magic P10R");
        check(head0_beats[0][31:0] == 32'h5230_3150, "vector sanity: forced-HEAD bundle magic");
        check(desc_one_mem[0][15:8] == 8'hFF, "vector sanity: one-node descriptor ends the chain");
        check(desc_mem[0][127:120] == 8'd0 && desc_mem[83][127:120] == 8'd83, "vector sanity: descriptor node ids");
        check(exp_node_mem[0][8:0] == 9'd128, "vector sanity: node 0 has 128 pixels");
        check(n46_desc[0][127:120] == 8'd46 && n59_desc[0][127:120] == 8'd59 && n80_desc[0][127:120] == 8'd80 &&
              n02_desc[0][127:120] == 8'd2 && n10_desc[0][127:120] == 8'd10, "vector sanity: one-node tables carry nodes 46, 59, 80, 2, 10");
        check(exp_head_mem[59][103:96] == 8'd59 && exp_head_mem[59][111:104] == 8'd1, "vector sanity: node 59 is a model-1 head");
        if (errors != 0) finish_tb;

        nscen = 0;
        check(fcase >= 0 && fcase <= 18, "+FCASE selects an existing fault case (0 = all, 1..18)");
        check(srconly < NSRC, "+SRCONLY selects an existing fault source (0..15)");
        if (!$value$plusargs("ONLY=%s", only)) only = "all";
        if ($test$plusargs("FULL84")) begin
            scen_full84;
            nscen = nscen + 1;
            final_checks(0);
        end else begin
            if (only == "all" || only == "smoke")    begin scen_smoke; nscen = nscen + 1; end
            if (only == "all" || only == "fault")    begin scen_fault; nscen = nscen + 1; end
            if (only == "all" || only == "chain")    begin scen_chain; nscen = nscen + 1; end
            if (only == "all" || only == "head0")    begin scen_head0; nscen = nscen + 1; end
            if (only == "all" || only == "faults")   begin scen_faults; nscen = nscen + 1; end
            if (only == "all" || only == "wb")       begin scen_wb; nscen = nscen + 1; end
            if (only == "all" || only == "idle")     begin scen_idle; nscen = nscen + 1; end
            if (only == "all" || only == "blind")    begin scen_blind; nscen = nscen + 1; end
            if (only == "all" || only == "stall")    begin scen_stall; nscen = nscen + 1; end
            if (only == "all" || only == "head46")   begin scen_headn(46, 2'd0, "head46"); nscen = nscen + 1; end
            if (only == "all" || only == "head59")   begin scen_headn(59, 2'd1, "head59"); nscen = nscen + 1; end
            if (only == "all" || only == "dense")    begin scen_dense(2, "dense"); nscen = nscen + 1; end
            if (only == "all" || only == "spike")    begin scen_dense(10, "spike"); nscen = nscen + 1; end
            if (only == "all" || only == "longw")    begin scen_longw; nscen = nscen + 1; end
            if (only == "all" || only == "drain")    begin scen_drain; nscen = nscen + 1; end
            if (only == "all" || only == "headpat")  begin scen_headpat; nscen = nscen + 1; end
            if (only == "all" || only == "midreset") begin scen_midreset; nscen = nscen + 1; end
            if (only == "all" || only == "early")    begin scen_early; nscen = nscen + 1; end
            if (only == "all" || only == "gate")     begin scen_gate; nscen = nscen + 1; end
            check(nscen > 0, "+ONLY names a known scenario");
            final_checks(only == "all");
        end
        finish_tb;
    end
endmodule
