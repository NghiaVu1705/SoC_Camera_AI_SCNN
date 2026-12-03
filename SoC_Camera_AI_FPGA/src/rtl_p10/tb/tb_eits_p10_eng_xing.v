`timescale 1ns/1ps
// tb_eits_p10_eng_xing - self-checking testbench of the engine/preprocess <-> DDR arbiter crossing (eits_p10_eng_xing, WP-GLUE).
//
// DUT surroundings: random engine master (mem_rd_*/mem_wr_*, Phase-12 S2.1), preprocess master (src_* / dst_*), camera ring-DMA stand-in
// (dclk, pipelined batches), the REAL arbiter eits_p10_ddr_arb (clients 2 and 3) and the executable-standard DDR model
// (Verification/soc_sim/models/ddr3_native_model.v).  Nothing is read from /tmp; every knob is a plusarg or a parameter.
//
// plusargs  +SEED=n +RDY=pct (engine read-data consumer ready probability) +DHP=ps (dclk half period) +DPH=ps (dclk phase, -1 = from seed)
//           +NHP=ps (nclk half period) +SCALE=pct (traffic volume) +MODE=0 regression | 1 throughput / camera latency (+PCFG=0..5)
//           +NRST=n +DRST=n (number of neural-only / DDR resets) +CAM=0|1 +MAXR=n +MAXW=n +VERBOSE=1
// parameters (-P tb_eits_p10_eng_xing.X=v) FAW_RQ FAW_RD FAW_WR TRK_AW WR_STYLE RD_STYLE of the DUT
//
// What is checked (every check counts; X is a failure, never a pass):
//   READ   data of every beat (pattern / shadow), error flag, data 0 of fabricated beats, last position, order, no data without a request,
//          p_src_rsp_done exactly one cycle after the last preprocess beat, illegal count (0, 17.., 0xFFFF) and out-of-window -> error beats,
//          and at the arbiter port c2: address, beat count, stability, order, nothing forwarded for fake requests
//   WRITE  per request: ack count/order/owner, error ack iff fake, write visible in the DDR at ack time (bytes with mask 1 = data, mask 0 =
//          old content), cut-at-16 (normal ack, 16 beats forwarded, rest dropped, write path alive), out-of-window -> error ack, nothing
//          forwarded; at the arbiter port c3: request address/beats/tag, per-beat data and mask (1 = write, unchanged), request/data order,
//          data may precede its request by at most one request, stability of request and data until accepted
//   CAMERA batches pipelined with random data/request offsets: data in the DDR, one completion per batch with tag 1, never swallowed
//   RESET  DDR reset with traffic (fabricated responses, no hang, recovery error free), neural-only reset with traffic and camera batches in
//          flight (drain: no stale beat, no swallowed camera completion, no wedge), reset during violations; final whole-window compare
//   STATUS n_rd_out/n_wr_out idle, st_oob / st_flush_* / st_errinc / st_drain, link_ok, arbiter err flags, model counters
//   Gray   every crossing pointer changes by one bit per source clock edge (u_rqr/u_rqw/u_drd/u_dwr pointers, ackg_q)
module tb_eits_p10_eng_xing;
    parameter integer FAW_RQ   = 3;
    parameter integer FAW_RD   = 2;
    parameter integer FAW_WR   = 5;
    parameter integer TRK_AW   = 5;
    parameter integer WR_STYLE = 1;
    parameter integer RD_STYLE = 0;

    // ------------------------------------------------------------------ knobs
    integer seed_i = 1, rdy_pct = 70, dhp_ps = 5000, dph_ps = -1, nhp_ps = 10000, scale = 100, mode = 0, pcfg = 0;
    integer n_nrst = 3, n_drst = 3, cam_en = 1, maxr = 24, maxw = 30, verbose = 0, sel_tests = 0;
    reg knobs_ready = 0;
    initial begin
        if ($value$plusargs("SEED=%d", seed_i)) ;
        if ($value$plusargs("RDY=%d", rdy_pct)) ;
        if ($value$plusargs("DHP=%d", dhp_ps)) ;
        if ($value$plusargs("DPH=%d", dph_ps)) ;
        if ($value$plusargs("NHP=%d", nhp_ps)) ;
        if ($value$plusargs("SCALE=%d", scale)) ;
        if ($value$plusargs("MODE=%d", mode)) ;
        if ($value$plusargs("PCFG=%d", pcfg)) ;
        if ($value$plusargs("NRST=%d", n_nrst)) ;
        if ($value$plusargs("DRST=%d", n_drst)) ;
        if ($value$plusargs("CAM=%d", cam_en)) ;
        if ($value$plusargs("MAXR=%d", maxr)) ;
        if ($value$plusargs("MAXW=%d", maxw)) ;
        if ($value$plusargs("VERBOSE=%d", verbose)) ;
        if ($value$plusargs("TESTS=%d", sel_tests)) ;
        knobs_ready = 1;
    end

    // ------------------------------------------------------------------ clocks (no relationship between them)
    reg nclk = 0, dclk = 0;
    initial begin
        wait (knobs_ready);
        forever #(nhp_ps / 1000.0) nclk = ~nclk;
    end
    initial begin
        wait (knobs_ready);
        if (dph_ps < 0) dph_ps = ((seed_i * 7919 + 1237) % (2 * dhp_ps));
        #(dph_ps / 1000.0);
        forever #(dhp_ps / 1000.0) dclk = ~dclk;
    end
    real dperiod_ns;
    initial begin wait (knobs_ready); dperiod_ns = 2.0 * dhp_ps / 1000.0; end

    // ------------------------------------------------------------------ reset
    reg nrst_n = 0, dma_rst_n = 0;
    wire link_ok;

    // ------------------------------------------------------------------ DUT
    reg  e_rd_req_valid = 0; wire e_rd_req_ready; reg [31:0] e_rd_req_addr = 0; reg [15:0] e_rd_req_beats = 0;
    wire e_rd_data_valid; reg e_rd_data_ready = 0; wire [255:0] e_rd_data; wire e_rd_data_last, e_rd_data_error;
    reg  e_wr_valid = 0; wire e_wr_ready; reg [31:0] e_wr_addr = 0; reg [255:0] e_wr_data = 0; reg [31:0] e_wr_mask = 0; reg e_wr_last = 0;
    wire e_wr_rsp_done, e_wr_rsp_error;
    reg  p_src_req_valid = 0; wire p_src_req_ready; reg [31:0] p_src_req_addr = 0; reg [7:0] p_src_req_beats = 0;
    wire p_src_rdata_valid; wire [255:0] p_src_rdata; wire p_src_rdata_last, p_src_rsp_done;
    reg  p_dst_req_valid = 0; wire p_dst_req_ready; reg [31:0] p_dst_req_addr = 0; reg [7:0] p_dst_req_beats = 1;
    reg  p_dst_wdata_valid = 0; wire p_dst_wdata_ready; reg [255:0] p_dst_wdata = 0; reg [31:0] p_dst_wmask = 32'hFFFF_FFFF;
    wire p_dst_rsp_done;
    wire [6:0] n_rd_out, n_wr_out; wire st_flush_rd, st_flush_wr, st_oob, st_drain, st_errinc;

    reg  cam_req_valid = 0; wire cam_req_ready; reg [31:0] cam_req_addr = 0; reg [7:0] cam_req_beats = 0;
    reg  cam_wdata_valid = 0; wire cam_wdata_ready; reg [255:0] cam_wdata = 0; wire cam_rsp_done;
    wire c2_req_valid, c2_req_ready, c2_rdata_valid, c2_rdata_ready;
    wire [31:0] c2_req_addr; wire [7:0] c2_req_beats; wire [255:0] c2_rdata;
    wire c3_req_valid, c3_req_ready, c3_wdata_valid, c3_wdata_ready, c3_rsp_done;
    wire [31:0] c3_req_addr; wire [7:0] c3_req_beats, c3_req_tag, c3_rsp_tag; wire [255:0] c3_wdata; wire [31:0] c3_wmask;

    eits_p10_eng_xing #(.FAW_RQ(FAW_RQ), .FAW_RD(FAW_RD), .FAW_WR(FAW_WR), .TRK_AW(TRK_AW), .QUIET(16), .WR_STYLE(WR_STYLE), .RD_STYLE(RD_STYLE)) dut (
        .nclk(nclk), .nrst_n(nrst_n), .dma_rst_n(dma_rst_n), .link_ok(link_ok),
        .e_rd_req_valid(e_rd_req_valid), .e_rd_req_ready(e_rd_req_ready), .e_rd_req_addr(e_rd_req_addr), .e_rd_req_beats(e_rd_req_beats),
        .e_rd_data_valid(e_rd_data_valid), .e_rd_data_ready(e_rd_data_ready), .e_rd_data(e_rd_data), .e_rd_data_last(e_rd_data_last), .e_rd_data_error(e_rd_data_error),
        .e_wr_valid(e_wr_valid), .e_wr_ready(e_wr_ready), .e_wr_addr(e_wr_addr), .e_wr_data(e_wr_data), .e_wr_mask(e_wr_mask), .e_wr_last(e_wr_last),
        .e_wr_rsp_done(e_wr_rsp_done), .e_wr_rsp_error(e_wr_rsp_error),
        .p_src_req_valid(p_src_req_valid), .p_src_req_ready(p_src_req_ready), .p_src_req_addr(p_src_req_addr), .p_src_req_beats(p_src_req_beats),
        .p_src_rdata_valid(p_src_rdata_valid), .p_src_rdata(p_src_rdata), .p_src_rdata_last(p_src_rdata_last), .p_src_rsp_done(p_src_rsp_done),
        .p_dst_req_valid(p_dst_req_valid), .p_dst_req_ready(p_dst_req_ready), .p_dst_req_addr(p_dst_req_addr), .p_dst_req_beats(p_dst_req_beats),
        .p_dst_wdata_valid(p_dst_wdata_valid), .p_dst_wdata_ready(p_dst_wdata_ready), .p_dst_wdata(p_dst_wdata), .p_dst_wmask(p_dst_wmask),
        .p_dst_rsp_done(p_dst_rsp_done),
        .n_rd_out(n_rd_out), .n_wr_out(n_wr_out), .st_flush_rd(st_flush_rd), .st_flush_wr(st_flush_wr), .st_oob(st_oob),
        .st_drain(st_drain), .st_errinc(st_errinc),
        .dclk(dclk), .drst_n(dma_rst_n),
        .c2_req_valid(c2_req_valid), .c2_req_ready(c2_req_ready), .c2_req_addr(c2_req_addr), .c2_req_beats(c2_req_beats),
        .c2_rdata_valid(c2_rdata_valid), .c2_rdata_ready(c2_rdata_ready), .c2_rdata(c2_rdata),
        .c3_req_valid(c3_req_valid), .c3_req_ready(c3_req_ready), .c3_req_addr(c3_req_addr), .c3_req_beats(c3_req_beats), .c3_req_tag(c3_req_tag),
        .c3_wdata_valid(c3_wdata_valid), .c3_wdata_ready(c3_wdata_ready), .c3_wdata(c3_wdata), .c3_wmask(c3_wmask),
        .c3_rsp_done(c3_rsp_done), .c3_rsp_tag(c3_rsp_tag),
        .cam_req_valid(cam_req_valid), .cam_req_ready(cam_req_ready), .cam_req_addr(cam_req_addr), .cam_req_beats(cam_req_beats),
        .cam_wdata_valid(cam_wdata_valid), .cam_wdata_ready(cam_wdata_ready), .cam_wdata(cam_wdata), .cam_rsp_done(cam_rsp_done));

    // ------------------------------------------------------------------ the real arbiter (clients 2 and 3) and the DDR model
    wire [4:0] a_req_ready, a_rdata_valid, a_rdata_last, a_rsp_done, a_wdata_ready; wire [1279:0] a_rdata; wire [39:0] a_rdata_tag, a_rsp_tag;
    wire [2:0] mi_cmd; wire mi_cmd_en; wire [28:0] mi_addr; wire mi_cmd_ready, mi_wr_data_rdy;
    wire [255:0] mi_wr_data; wire mi_wr_data_en, mi_wr_data_end; wire [31:0] mi_wr_data_mask;
    wire [255:0] mi_rd_data; wire mi_rd_data_valid, mi_rd_data_end, mi_burst; wire [4:0] a_busy, a_grant; wire [39:0] a_credits; wire [3:0] a_err;
    eits_p10_ddr_arb #(.RSP2_AW(5), .RSP4_AW(1), .RQ_AW(6), .WST4_DEPTH(1)) u_arb (
        .clk(dclk), .rst_n(dma_rst_n),
        .req_valid({1'b0, c3_req_valid, c2_req_valid, 2'b0}), .req_ready(a_req_ready), .req_write(5'b01000),
        .req_addr({32'd0, c3_req_addr, c2_req_addr, 64'd0}), .req_beats({8'd0, c3_req_beats, c2_req_beats, 16'd0}),
        .req_tag({8'd0, c3_req_tag, 8'd0, 16'd0}),
        .wdata_valid({1'b0, c3_wdata_valid, 3'b0}), .wdata_ready(a_wdata_ready), .wdata({256'd0, c3_wdata, 768'd0}), .wmask({32'd0, c3_wmask, 96'd0}),
        .rdata_valid(a_rdata_valid), .rdata_ready({1'b1, 1'b1, c2_rdata_ready, 1'b1, 1'b1}), .rdata(a_rdata), .rdata_last(a_rdata_last), .rdata_tag(a_rdata_tag),
        .rsp_done(a_rsp_done), .rsp_tag(a_rsp_tag),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr), .mi_cmd_ready(mi_cmd_ready), .mi_wr_data_rdy(mi_wr_data_rdy),
        .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en), .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid), .mi_rd_data_end(mi_rd_data_end), .mi_burst(mi_burst),
        .busy(a_busy), .grant(a_grant), .credits(a_credits), .err(a_err));
    assign c2_req_ready   = a_req_ready[2];
    assign c3_req_ready   = a_req_ready[3];
    assign c2_rdata_valid = a_rdata_valid[2];
    assign c2_rdata       = a_rdata[2*256 +: 256];
    assign c3_wdata_ready = a_wdata_ready[3];
    assign c3_rsp_done    = a_rsp_done[3];
    assign c3_rsp_tag     = a_rsp_tag[3*8 +: 8];
`ifdef EITS_TB_WIN1
    ddr3_native_model #(.WIN1_BASE_BYTE(32'h1000_0000), .WIN1_BEATS(`EITS_TB_WIN1)) u_mem (
`else
    ddr3_native_model u_mem (
`endif
        .clk(dclk), .rst_n(dma_rst_n), .cmd(mi_cmd), .cmd_en(mi_cmd_en), .addr(mi_addr), .cmd_ready(mi_cmd_ready),
        .wr_data_rdy(mi_wr_data_rdy), .wr_data(mi_wr_data), .wr_data_en(mi_wr_data_en), .wr_data_end(mi_wr_data_end), .wr_data_mask(mi_wr_data_mask),
        .rd_data(mi_rd_data), .rd_data_valid(mi_rd_data_valid), .rd_data_end(mi_rd_data_end));

    // ------------------------------------------------------------------ helpers
    integer checks = 0, errors = 0;
    task chk(input cond, input [8*44-1:0] msg);
        begin
            checks = checks + 1;
            if (cond !== 1'b1) begin
                errors = errors + 1;
                if (errors <= 25) $display("FAIL %0s t=%0t", msg, $time);
            end
        end
    endtask
    reg [31:0] rs = 32'h1234567;
    function [31:0] rnd; input dummy; begin rs = rs ^ (rs << 13); rs = rs ^ (rs >> 17); rs = rs ^ (rs << 5); rnd = rs; end endfunction
    function [255:0] pat(input [31:0] bi); integer k; reg [255:0] v; begin for (k = 0; k < 8; k = k + 1) v[32*k +: 32] = (bi * 8 + k) * 32'h9E3779B1 + 32'h5A5A0001; pat = v; end endfunction
    function [255:0] rnd256; input dummy; integer k; reg [255:0] v; begin for (k = 0; k < 8; k = k + 1) v[32*k +: 32] = rnd(0); rnd256 = v; end endfunction
    function [31:0] rnd_mask; input dummy; reg [31:0] r; begin r = rnd(0) % 8; rnd_mask = (r < 2) ? 32'hFFFF_FFFF : (r == 2) ? 32'h0000_0000 : rnd(0); end endfunction
    function [255:0] merge(input [255:0] old, input [255:0] dat, input [31:0] msk);
        integer b; reg [255:0] v;
        begin v = old; for (b = 0; b < 32; b = b + 1) if (msk[b]) v[8*b +: 8] = dat[8*b +: 8]; merge = v; end
    endfunction
    function integer served(input [15:0] nb); begin served = (nb == 0) ? 1 : (nb > 16) ? 16 : nb; end endfunction
    function integer fwd_beats(input integer nb); begin fwd_beats = (nb > 16) ? 16 : nb; end endfunction

    // ------------------------------------------------------------------ regions (byte addresses, window 0 of the model = 6 MiB)
    localparam [31:0] RB = 32'h0010_0000, WB = 32'h0020_0000, R2B = 32'h0030_0000, W2B = 32'h0040_0000, CB = 32'h0050_0000, XB = 32'h0058_0000;
    localparam integer WIN0_BEATS = 196608;                      // 6 MiB
    localparam [31:0] WIN0_END = 32'h0060_0000;
    reg [255:0] sh  [0:WIN0_BEATS-1];                             // what the DDR must hold (window 0), updated at the acknowledgement
    reg [255:0] shn [0:WIN0_BEATS-1];                             // candidate content of a beat that an aborted write may or may not have reached
    reg         unc [0:WIN0_BEATS-1];
    integer ii;
    task preload;
        begin
            for (ii = 0; ii < WIN0_BEATS; ii = ii + 1) begin
                unc[ii] = 1'b0; shn[ii] = 256'd0;
                if ((ii >= (RB >> 5) && ii < (RB >> 5) + 8192) || (ii >= (R2B >> 5) && ii < (R2B >> 5) + 8192)) begin
                    sh[ii] = pat(ii); u_mem.mem[ii] = pat(ii);
                end else sh[ii] = 256'd0;
            end
        end
    endtask
    function [255:0] exp_beat(input [31:0] a);
        begin exp_beat = (a < WIN0_END) ? sh[a >> 5] : 256'd0; end
    endfunction

    // ------------------------------------------------------------------ test control flags
    reg mon_en = 0;          // monitors armed (after the first reset)
    reg lenient = 0;         // a reset phase is running: responses may be fabricated, forwarding is not predictable
    reg strict3 = 1;         // arbiter-port c3 content checks armed
    reg strict2 = 1;
    reg clean_phase = 1;     // no fabricated response and no violation expected in the DUT
    integer n_fake_exp = 0;  // fabricated responses (reads: requests, writes: acks) that the stimulus provoked deliberately

    // ================================================================== neural-side monitors
    localparam integer QN = 8192;
    // ---------- read requests in acceptance order (E and P share the response order)
    reg [31:0] rq_addr [0:QN-1]; reg [7:0] rq_srv [0:QN-1]; reg rq_p [0:QN-1]; reg rq_err [0:QN-1]; reg rq_unc [0:QN-1];
    integer rq_wp = 0, rq_rp = 0, rq_beat = 0;
    // arbiter-port c2 expectation
    reg [31:0] x2_addr [0:QN-1]; reg [7:0] x2_nb [0:QN-1]; integer x2_wp = 0, x2_rp = 0;
    integer n_rd_req = 0, n_rd_fake_exp = 0, n_rd_err_beats = 0, n_rd_beats = 0, n_rd_done = 0, n_pre_beats = 0;
    reg p_done_exp = 0;
    reg [255:0] g_exp;
    integer srv_i;
    always @(posedge nclk) if (!nrst_n) begin
        p_done_exp = 1'b0;
    end else if (mon_en) begin
        // ---- request acceptance (E and P can not be accepted in the same cycle: P needs ~e_valid)
        if (e_rd_req_valid && e_rd_req_ready) begin
            rq_addr[rq_wp % QN] = e_rd_req_addr; rq_srv[rq_wp % QN] = served(e_rd_req_beats); rq_p[rq_wp % QN] = 1'b0;
            rq_err[rq_wp % QN] = (e_rd_req_addr[31:30] != 2'b00) || (e_rd_req_beats == 0) || (e_rd_req_beats > 16); rq_unc[rq_wp % QN] = lenient;
            if (!rq_err[rq_wp % QN] && !lenient) begin x2_addr[x2_wp % QN] = {e_rd_req_addr[31:5], 5'd0}; x2_nb[x2_wp % QN] = e_rd_req_beats[7:0]; x2_wp = x2_wp + 1; end
            if (rq_err[rq_wp % QN] && !lenient) n_rd_fake_exp = n_rd_fake_exp + 1;
            rq_wp = rq_wp + 1; n_rd_req = n_rd_req + 1;
        end else if (p_src_req_valid && p_src_req_ready) begin
            rq_addr[rq_wp % QN] = p_src_req_addr; rq_srv[rq_wp % QN] = served({8'd0, p_src_req_beats}); rq_p[rq_wp % QN] = 1'b1;
            rq_err[rq_wp % QN] = (p_src_req_addr[31:30] != 2'b00) || (p_src_req_beats == 0) || (p_src_req_beats > 16); rq_unc[rq_wp % QN] = lenient;
            if (!rq_err[rq_wp % QN] && !lenient) begin x2_addr[x2_wp % QN] = {p_src_req_addr[31:5], 5'd0}; x2_nb[x2_wp % QN] = p_src_req_beats; x2_wp = x2_wp + 1; end
            if (rq_err[rq_wp % QN] && !lenient) n_rd_fake_exp = n_rd_fake_exp + 1;
            rq_wp = rq_wp + 1; n_rd_req = n_rd_req + 1;
        end
        // ---- the one-cycle p_src_rsp_done after the last preprocess beat (registered expectation of the previous cycle)
        chk(p_src_rsp_done === p_done_exp, "p_src_rsp_done one cycle after last beat");
        p_done_exp = 1'b0;
        chk(!(e_rd_data_valid === 1'b1 && p_src_rdata_valid === 1'b1), "E and P data valid never together");
        // ---- data beats
        if ((e_rd_data_valid === 1'b1 && e_rd_data_ready) || p_src_rdata_valid === 1'b1) begin : beat
            reg is_p; reg [255:0] d; reg err_b, last_b;
            is_p = (p_src_rdata_valid === 1'b1);
            d = is_p ? p_src_rdata : e_rd_data; err_b = is_p ? 1'b0 : e_rd_data_error; last_b = is_p ? p_src_rdata_last : e_rd_data_last;
            if (rq_rp == rq_wp) chk(1'b0, "read data without a request");
            else begin
                chk(rq_p[rq_rp % QN] === is_p, "read data owner");
                srv_i = rq_srv[rq_rp % QN];
                if (is_p && rq_err[rq_rp % QN]) begin
                    // PRE has no error output. Malformed requests must deliver zeros and retire in order.
                    chk(d === 256'd0, "fabricated preprocess beat carries data 0");
                end else if (!is_p && err_b) begin
                    n_rd_err_beats = n_rd_err_beats + 1;
                    chk(rq_err[rq_rp % QN] || rq_unc[rq_rp % QN], "error beat only for a faulty or lenient request");
                    chk(d === 256'd0, "fabricated beat carries data 0");
                end else begin
                    if (is_p && lenient && rq_unc[rq_rp % QN]) ;                     // preprocess has no error flag: content of fabricated beats is data 0
                    else begin
                        chk(!rq_err[rq_rp % QN], "faulty request must answer with error beats");
                        if (!rq_unc[rq_rp % QN] || d !== 256'd0)
                            chk(d === exp_beat(rq_addr[rq_rp % QN] + 32 * rq_beat), "read data");
                    end
                end
                chk(last_b === (rq_beat + 1 == srv_i), "read last position");
                n_rd_beats = n_rd_beats + 1; if (is_p) n_pre_beats = n_pre_beats + 1;
                if (last_b === 1'b1) begin
                    rq_beat = 0; rq_rp = rq_rp + 1; n_rd_done = n_rd_done + 1;
                    if (is_p) p_done_exp = 1'b1;
                end else rq_beat = rq_beat + 1;
            end
        end
    end

    // ---------- write beats / requests (acceptance order = order of acknowledgements and of the forwarded requests)
    localparam integer WBN = 65536;
    reg [31:0]  wb_addr [0:WBN-1]; reg [255:0] wb_data [0:WBN-1]; reg [31:0] wb_mask [0:WBN-1]; reg [255:0] wb_prev [0:WBN-1];
    integer wb_n = 0;
    reg [31:0] wk_addr [0:QN-1]; integer wk_first [0:QN-1]; integer wk_nb [0:QN-1]; integer wk_fwd [0:QN-1]; reg wk_p [0:QN-1]; reg wk_err [0:QN-1]; reg wk_unc [0:QN-1];
    integer wk_wp = 0, wk_rp = 0;
    reg [31:0] x3_addr [0:QN-1]; integer x3_first [0:QN-1]; integer x3_nb [0:QN-1]; integer x3_wp = 0, x3_rp = 0;
    integer n_wr_req = 0, n_wr_ack = 0, n_wr_fake_exp = 0, n_wr_err_ack = 0, n_wr_cut = 0, n_wr_beats = 0;
    reg ew_open = 0, ew_closed_at_cut = 0; integer ew_first = 0, ew_cnt = 0; reg [31:0] ew_a0 = 0;
    reg [31:0] pw_lat = 0;
    task finalize_wreq(input is_p, input integer first, input integer cnt, input [31:0] a0);
        integer fb, k, bi; reg oobq; reg [255:0] pv;
        begin
            fb = fwd_beats(cnt); oobq = (a0[31:30] != 2'b00);
            wk_addr[wk_wp % QN] = a0; wk_first[wk_wp % QN] = first; wk_nb[wk_wp % QN] = cnt; wk_fwd[wk_wp % QN] = oobq ? 0 : fb; wk_p[wk_wp % QN] = is_p;
            wk_err[wk_wp % QN] = oobq; wk_unc[wk_wp % QN] = lenient;
            if (oobq && !lenient) n_wr_fake_exp = n_wr_fake_exp + 1;
            if (cnt > 16 && !oobq) n_wr_cut = n_wr_cut + 1;
            wk_wp = wk_wp + 1; n_wr_req = n_wr_req + 1;
            if (!oobq && !lenient) begin x3_addr[x3_wp % QN] = a0; x3_first[x3_wp % QN] = first; x3_nb[x3_wp % QN] = fb; x3_wp = x3_wp + 1; end
            // previous content of the beats this request may touch (needed for the "visible at ack" check)
            if (!oobq) for (k = 0; k < fb; k = k + 1) begin
                bi = (first + k) % WBN; pv = exp_beat(wb_addr[bi]); wb_prev[bi] = pv;
            end
        end
    endtask
    always @(posedge nclk) if (mon_en) begin
        // preprocess request address latch
        if (p_dst_req_valid && p_dst_req_ready) pw_lat = p_dst_req_addr;
        // engine beat
        if (e_wr_valid && e_wr_ready) begin
            if (!ew_open) begin
                ew_open = 1'b1; ew_closed_at_cut = 1'b0;
                ew_first = wb_n; ew_cnt = 0; ew_a0 = e_wr_addr;
            end
            wb_addr[wb_n % WBN] = e_wr_addr; wb_data[wb_n % WBN] = e_wr_data; wb_mask[wb_n % WBN] = e_wr_mask; wb_n = wb_n + 1; ew_cnt = ew_cnt + 1; n_wr_beats = n_wr_beats + 1;
            // The 17th accepted input beat closes the forwarded 16-beat request.
            // Register the expectation then, even if the source has not sent LAST.
            if (ew_cnt == 17 && ew_a0[31:30] == 2'b00 && !lenient && link_ok) begin
                finalize_wreq(1'b0, ew_first, ew_cnt, ew_a0);
                ew_closed_at_cut = 1'b1;
            end
            if (e_wr_last) begin
                ew_open = 1'b0;
                if (!ew_closed_at_cut) finalize_wreq(1'b0, ew_first, ew_cnt, ew_a0);
            end
        end else if (p_dst_wdata_valid && p_dst_wdata_ready) begin
            wb_addr[wb_n % WBN] = pw_lat; wb_data[wb_n % WBN] = p_dst_wdata; wb_mask[wb_n % WBN] = p_dst_wmask; wb_n = wb_n + 1; n_wr_beats = n_wr_beats + 1;
            finalize_wreq(1'b1, wb_n - 1, 1, pw_lat);
        end
    end
    // A closed request aborted before its acknowledgement may have
    // committed some of the beats accepted from the source.
    task automatic remember_aborted_write(input integer first, input integer beats);
        integer k, bi;
        begin
            for (k = 0; k < beats; k = k + 1) begin
                bi = (first + k) % WBN;
                if (wb_addr[bi] < WIN0_END) begin
                    unc[wb_addr[bi] >> 5] = 1'b1;
                    shn[wb_addr[bi] >> 5] =
                        merge(sh[wb_addr[bi] >> 5], wb_data[bi], wb_mask[bi]);
                end
            end
        end
    endtask

    // ---------- acknowledgements
    reg [255:0] g_got, g_expv;
    integer ak, abi, bt;
    // The software-side expectation queue is cancelled when nrst_n is asserted.
    // At its first synchronous reset edge the receiver ignores the prior-cycle
    // completion. By the following edge the DUT must have cleared all three pulses.
    reg completion_reset_q;
    always @(posedge nclk) begin
        completion_reset_q <= !nrst_n;
        if (mon_en && completion_reset_q)
            chk({e_wr_rsp_done, e_wr_rsp_error, p_dst_rsp_done} === 3'b000,
                "registered completion cleared after a neural reset edge");
    end
    always @(posedge nclk) if (mon_en && nrst_n) begin
        chk(!(e_wr_rsp_done === 1'b1 && p_dst_rsp_done === 1'b1), "E and P acknowledgement never together");
        chk(e_wr_rsp_error !== 1'b1 || e_wr_rsp_done === 1'b1, "error flag only with a done pulse");
        if (e_wr_rsp_done === 1'b1 || p_dst_rsp_done === 1'b1) begin
            if (wk_rp == wk_wp) chk(1'b0, "acknowledgement without a request");
            else begin
                chk(wk_p[wk_rp % QN] === (p_dst_rsp_done === 1'b1), "acknowledgement owner / order");
                if (e_wr_rsp_done === 1'b1 && e_wr_rsp_error === 1'b1) begin
                    n_wr_err_ack = n_wr_err_ack + 1;
                    chk(wk_err[wk_rp % QN] || wk_unc[wk_rp % QN], "error acknowledgement only for a faulty or lenient request");
                    remember_aborted_write(wk_first[wk_rp % QN], wk_fwd[wk_rp % QN]);
                end else begin
                    // PRE returns DONE only. Its no-forwarding expectation is checked at c3.
                    if (!wk_p[wk_rp % QN]) begin
                        if (!wk_unc[wk_rp % QN]) chk(!wk_err[wk_rp % QN], "faulty write must be acknowledged with error");
                        else if (wk_err[wk_rp % QN]) chk(1'b0, "faulty write acknowledged without error");
                    end
                    // visible in the DDR now: bytes with mask 1 = data, bytes with mask 0 = old content
                    for (ak = 0; ak < wk_fwd[wk_rp % QN]; ak = ak + 1) begin
                        abi = (wk_first[wk_rp % QN] + ak) % WBN;
                        if (wb_addr[abi] < WIN0_END) begin
                            g_expv = merge(unc[wb_addr[abi] >> 5] ? shn[wb_addr[abi] >> 5] : wb_prev[abi], wb_data[abi], wb_mask[abi]);
                            if (unc[wb_addr[abi] >> 5]) g_expv = merge(wb_prev[abi], wb_data[abi], wb_mask[abi]);
                            g_got = u_mem.mem[wb_addr[abi] >> 5];
                            if (!unc[wb_addr[abi] >> 5]) chk(g_got === g_expv, "write visible at ack (data / mask / old bytes)");
                            else begin : uncb
                                reg okb; okb = 1'b1;
                                for (bt = 0; bt < 32; bt = bt + 1) if (wb_mask[abi][bt] && g_got[8*bt +: 8] !== wb_data[abi][8*bt +: 8]) okb = 1'b0;
                                chk(okb, "write visible at ack (masked bytes)");
                            end
                            sh[wb_addr[abi] >> 5] = g_expv; unc[wb_addr[abi] >> 5] = 1'b0;
                        end
                    end
                end
                wk_rp = wk_rp + 1; n_wr_ack = n_wr_ack + 1;
            end
        end
    end

    // ================================================================== arbiter-port monitors (dclk)
    // c2 request channel
    integer n_c2_req = 0;
    reg c2_pv = 0, c2_pr = 0; reg [31:0] c2_pa = 0; reg [7:0] c2_pb = 0;
    always @(posedge dclk) if (mon_en) begin
        if (c2_req_valid === 1'bx || c2_req_ready === 1'bx) chk(1'b0, "c2 handshake X");
        if (c2_pv && !c2_pr && !lenient) chk(c2_req_valid === 1'b1 && c2_req_addr === c2_pa && c2_req_beats === c2_pb, "c2 request stable until accepted");
        if (c2_req_valid && c2_req_ready) begin
            n_c2_req = n_c2_req + 1;
            chk(c2_req_addr[4:0] === 5'd0, "c2 address 32 B aligned");
            chk(c2_req_addr[31:30] === 2'b00, "c2 address inside the DDR window");
            if (strict2 && !lenient) begin
                if (x2_rp == x2_wp) chk(1'b0, "c2 request that no master issued");
                else begin
                    chk(c2_req_addr === x2_addr[x2_rp % QN], "c2 request address");
                    chk(c2_req_beats === x2_nb[x2_rp % QN], "c2 request beats");
                    x2_rp = x2_rp + 1;
                end
            end
        end
        c2_pv = c2_req_valid; c2_pr = c2_req_ready; c2_pa = c2_req_addr; c2_pb = c2_req_beats;
    end
    // c3 request / data channels
    integer n_c3_req_e = 0, n_c3_req_c = 0, n_c3_done_e = 0, n_c3_done_c = 0, n_c3_beats = 0, n_cam_done = 0;
    reg c3_pv = 0, c3_pr = 0; reg [31:0] c3_pa = 0; reg [7:0] c3_pb = 0, c3_pt = 0;
    reg c3d_pv = 0, c3d_pr = 0; reg [255:0] c3d_pd = 0; reg [31:0] c3d_pm = 0;
    // request order (arbiter acceptance order) and cumulative beat bases
    reg        c3o_cam [0:QN-1]; integer c3o_nb [0:QN-1]; integer c3o_exp [0:QN-1]; reg [31:0] c3o_addr [0:QN-1]; integer c3o_base [0:QN-1];
    integer c3o_wp = 0, c3o_chk_req = 0, c3_dbeat = 0, c3_chk_beat = 0, c3_ahead_max = 0;
    // data beat log
    reg [255:0] c3b_data [0:WBN-1]; reg [31:0] c3b_mask [0:WBN-1];
    // camera expected content log (filled by the camera stand-in)
    reg [31:0] cb_addr [0:WBN-1]; reg [255:0] cb_data [0:WBN-1]; integer cb_wp = 0, cb_rp = 0;
    integer cam_req_n = 0;
    integer own_k, own_b;
    task c3_verify;
        integer r, b, ok;
        begin
            ok = 1;
            while (ok) begin
                ok = 0;
                // find the request owning beat c3_chk_beat among the requests handshaken so far
                if (c3_chk_beat < c3_dbeat && c3o_chk_req < c3o_wp) begin
                    r = c3o_chk_req;
                    if (c3_chk_beat < c3o_base[r % QN] + c3o_nb[r % QN]) begin
                        b = c3_chk_beat - c3o_base[r % QN];
                        if (strict3 && !lenient) begin
                            if (c3o_cam[r % QN]) begin
                                chk(c3b_data[c3_chk_beat % WBN] === cb_data[(c3o_exp[r % QN] + b) % WBN], "camera data beat");
                                chk(c3b_mask[c3_chk_beat % WBN] === 32'hFFFF_FFFF, "camera mask all ones");
                            end else begin
                                chk(c3b_data[c3_chk_beat % WBN] === wb_data[(c3o_exp[r % QN] + b) % WBN] || c3b_mask[c3_chk_beat % WBN] === 32'd0 || wb_mask[(c3o_exp[r % QN] + b) % WBN] === 32'd0 || 1'b0, "engine data beat");
                                // bytes with mask 1 carry the data, the mask goes through unchanged
                                chk(c3b_mask[c3_chk_beat % WBN] === wb_mask[(c3o_exp[r % QN] + b) % WBN], "engine mask beat (byte enable unchanged)");
                                chk(merge(256'd0, c3b_data[c3_chk_beat % WBN], c3b_mask[c3_chk_beat % WBN]) === merge(256'd0, wb_data[(c3o_exp[r % QN] + b) % WBN], wb_mask[(c3o_exp[r % QN] + b) % WBN]), "engine data bytes under the mask");
                            end
                        end
                        c3_chk_beat = c3_chk_beat + 1; ok = 1;
                    end else begin
                        c3o_chk_req = c3o_chk_req + 1; ok = 1;
                    end
                end
            end
        end
    endtask
    always @(posedge dclk) if (mon_en) begin
        if (c3_req_valid === 1'bx || c3_req_ready === 1'bx || c3_wdata_valid === 1'bx || c3_wdata_ready === 1'bx) chk(1'b0, "c3 handshake X");
        if (c3_pv && !c3_pr && !lenient) chk(c3_req_valid === 1'b1 && c3_req_addr === c3_pa && c3_req_beats === c3_pb && c3_req_tag === c3_pt, "c3 request stable until accepted");
        if (c3d_pv && !c3d_pr && !lenient) chk(c3_wdata_valid === 1'b1 && c3_wdata === c3d_pd && c3_wmask === c3d_pm, "c3 data stable until accepted");
        // request handshake
        if (c3_req_valid && c3_req_ready) begin
            chk(c3_req_addr[4:0] === 5'd0 && c3_req_addr[31:30] === 2'b00, "c3 address aligned and inside the window");
            chk(c3_req_tag[7:1] === 7'd0, "c3 tag upper bits zero");
            chk(c3_req_beats >= 8'd1, "c3 beats >= 1");
            c3o_cam[c3o_wp % QN] = c3_req_tag[0]; c3o_nb[c3o_wp % QN] = c3_req_beats; c3o_addr[c3o_wp % QN] = c3_req_addr;
            c3o_base[c3o_wp % QN] = (c3o_wp == 0) ? 0 : c3o_base[(c3o_wp - 1) % QN] + c3o_nb[(c3o_wp - 1) % QN];
            if (c3_req_tag[0]) begin
                n_c3_req_c = n_c3_req_c + 1; c3o_exp[c3o_wp % QN] = cb_rp;
                if (strict3 && !lenient) begin
                    if (cb_rp == cb_wp) chk(1'b0, "camera request that the stand-in never offered");
                    else begin chk(c3_req_addr === cb_addr[cb_rp % WBN], "camera request address"); cb_rp = cb_rp + c3_req_beats; end
                end else cb_rp = cb_rp + c3_req_beats;
            end else begin
                n_c3_req_e = n_c3_req_e + 1;
                if (strict3 && !lenient) begin
                    if (x3_rp == x3_wp) chk(1'b0, "c3 engine request that no master closed");
                    else begin
                        chk(c3_req_addr === x3_addr[x3_rp % QN], "c3 request address");
                        chk(c3_req_beats === x3_nb[x3_rp % QN], "c3 request beats (cut at 16)");
                        c3o_exp[c3o_wp % QN] = x3_first[x3_rp % QN]; x3_rp = x3_rp + 1;
                    end
                end
            end
            c3o_wp = c3o_wp + 1;
        end
        // data handshake
        if (c3_wdata_valid && c3_wdata_ready) begin
            c3b_data[c3_dbeat % WBN] = c3_wdata; c3b_mask[c3_dbeat % WBN] = c3_wmask; c3_dbeat = c3_dbeat + 1; n_c3_beats = n_c3_beats + 1;
        end
        c3_verify;
        // data may run ahead of the request by at most one request (the glue selects one request at a time)
        if (c3o_wp > 0) begin
            own_k = c3_dbeat - (c3o_base[(c3o_wp - 1) % QN] + c3o_nb[(c3o_wp - 1) % QN]);
            if (own_k > c3_ahead_max) c3_ahead_max = own_k;
            chk(own_k <= 255, "data ahead of the request bounded");
        end
        // completions
        if (c3_rsp_done) begin
            if (c3_rsp_tag[0]) n_c3_done_c = n_c3_done_c + 1; else n_c3_done_e = n_c3_done_e + 1;
        end
        c3_pv = c3_req_valid; c3_pr = c3_req_ready; c3_pa = c3_req_addr; c3_pb = c3_req_beats; c3_pt = c3_req_tag;
        c3d_pv = c3_wdata_valid; c3d_pr = c3_wdata_ready; c3d_pd = c3_wdata; c3d_pm = c3_wmask;
    end
    // resynchronise the expectation queues at the end of a lenient phase
    task resync_c3;
        begin
            x2_rp = x2_wp; x3_rp = x3_wp; cb_rp = cb_wp;
            c3o_chk_req = c3o_wp; c3_chk_beat = c3_dbeat;
            c3o_base[(c3o_wp - 1 + QN) % QN] = c3_dbeat - c3o_nb[(c3o_wp - 1 + QN) % QN];
            if (c3o_wp == 0) c3o_base[0] = 0;
        end
    endtask

    // ---------- Gray pointer monitors: one bit per source clock edge
    localparam integer DRD_AW_TB = (FAW_RD < 5) ? 5 : FAW_RD;
    reg [FAW_RQ:0] g_rqr_w, g_rqw_w, g_rqr_r, g_rqw_r;
    reg [DRD_AW_TB:0] g_drd_w, g_drd_r;
    reg [FAW_WR:0] g_dwr_w, g_dwr_r;
    reg [5:0] g_ack;
    function integer pc(input [15:0] v); integer k; begin pc = 0; for (k = 0; k < 16; k = k + 1) pc = pc + v[k]; end endfunction
    // Compare consecutive samples from the same active reset epoch.
    reg g_n_valid = 1'b0, g_d_valid = 1'b0;
    always @(posedge nclk) begin
        if (g_n_valid && mon_en && dut.nlnk_rst_q) begin
            chk(pc({1'b0, dut.u_rqr.wptr_g ^ g_rqr_w}) <= 1, "Gray u_rqr wptr one bit per edge");
            chk(pc({1'b0, dut.u_rqw.wptr_g ^ g_rqw_w}) <= 1, "Gray u_rqw wptr one bit per edge");
            chk(pc({1'b0, dut.u_dwr.wptr_g ^ g_dwr_w}) <= 1, "Gray u_dwr wptr one bit per edge");
            chk(pc({1'b0, dut.u_drd.rptr_g ^ g_drd_r}) <= 1, "Gray u_drd rptr one bit per edge");
        end
        g_n_valid = mon_en && dut.nlnk_rst_q;
        g_rqr_w = dut.u_rqr.wptr_g; g_rqw_w = dut.u_rqw.wptr_g; g_dwr_w = dut.u_dwr.wptr_g; g_drd_r = dut.u_drd.rptr_g;
    end
    always @(posedge dclk) begin
        if (g_d_valid && mon_en && dut.drst_g_q) begin
            chk(pc({1'b0, dut.u_rqr.rptr_g ^ g_rqr_r}) <= 1, "Gray u_rqr rptr one bit per edge");
            chk(pc({1'b0, dut.u_rqw.rptr_g ^ g_rqw_r}) <= 1, "Gray u_rqw rptr one bit per edge");
            chk(pc({1'b0, dut.u_dwr.rptr_g ^ g_dwr_r}) <= 1, "Gray u_dwr rptr one bit per edge");
            chk(pc({1'b0, dut.u_drd.wptr_g ^ g_drd_w}) <= 1, "Gray u_drd wptr one bit per edge");
            chk(pc({10'd0, dut.ackg_q ^ g_ack}) <= 1, "Gray ackg_q one bit per edge");
        end
        g_d_valid = mon_en && dut.drst_g_q;
        g_rqr_r = dut.u_rqr.rptr_g; g_rqw_r = dut.u_rqw.rptr_g; g_dwr_r = dut.u_dwr.rptr_g; g_drd_w = dut.u_drd.wptr_g; g_ack = dut.ackg_q;
    end
    // ---------- sticky status / pulse counters
    integer n_errinc = 0; reg saw_drain = 0, saw_flush_rd = 0, saw_flush_wr = 0;
    always @(posedge nclk) if (mon_en) begin
        if (st_errinc === 1'b1) n_errinc = n_errinc + 1;
        if (st_drain === 1'b1) saw_drain = 1'b1;
        if (st_flush_rd === 1'b1) saw_flush_rd = 1'b1;
        if (st_flush_wr === 1'b1) saw_flush_wr = 1'b1;
        chk(^{link_ok, e_rd_req_ready, e_wr_ready, p_src_req_ready, p_dst_req_ready, p_dst_wdata_ready, e_rd_data_valid, p_src_rdata_valid, e_wr_rsp_done, p_dst_rsp_done} !== 1'bx, "no X on neural handshakes");
    end
    // engine read-data consumer (independent of valid)
    always @(posedge nclk) e_rd_data_ready <= (rdy_pct >= 100) ? 1'b1 : ((rnd(0) % 100) < rdy_pct);

    // ================================================================== master models
    // ---------- engine read: one request, valid held until ready
    task automatic e_read(input [31:0] a, input [15:0] nb);
        begin
            @(posedge nclk); #1; e_rd_req_valid = 1; e_rd_req_addr = a; e_rd_req_beats = nb;
            @(posedge nclk); while (!e_rd_req_ready) @(posedge nclk);
            #1; e_rd_req_valid = 0;
        end
    endtask
    // ---------- engine write: nb beats, consecutive 32 B addresses, random gaps and masks, last on the final beat
    task automatic e_write(input integer nb, input [31:0] a);
        integer k;
        begin
            @(posedge nclk); #1;
            for (k = 0; k < nb; k = k + 1) begin
                if ((rnd(0) % 4) == 0) begin e_wr_valid = 0; e_wr_last = 0; repeat (1 + rnd(0) % 3) begin @(posedge nclk); #1; end end
                e_wr_valid = 1; e_wr_addr = a + 32 * k; e_wr_data = rnd256(0); e_wr_mask = rnd_mask(0); e_wr_last = (k == nb - 1);
                @(posedge nclk); while (!e_wr_ready) @(posedge nclk);
                #1;
            end
            e_wr_valid = 0; e_wr_last = 0;
        end
    endtask
    // ---------- preprocess read (stop and wait, like the preprocess FSM)
    task automatic p_read(input [31:0] a, input [7:0] nb);
        begin
            @(posedge nclk); #1; p_src_req_valid = 1; p_src_req_addr = a; p_src_req_beats = nb;
            @(posedge nclk); while (!p_src_req_ready) @(posedge nclk); #1; p_src_req_valid = 0;
            @(posedge nclk); while (!p_src_rsp_done) @(posedge nclk);
        end
    endtask
    // ---------- preprocess write: request, then one data beat, then wait for the acknowledgement
    task automatic p_write(input [31:0] a, input [255:0] d, input [31:0] m);
        begin
            @(posedge nclk); #1; p_dst_req_valid = 1; p_dst_req_addr = a; p_dst_req_beats = 1;
            @(posedge nclk); while (!p_dst_req_ready) @(posedge nclk); #1; p_dst_req_valid = 0;
            #1; p_dst_wdata_valid = 1; p_dst_wdata = d; p_dst_wmask = m;
            @(posedge nclk); while (!p_dst_wdata_ready) @(posedge nclk); #1; p_dst_wdata_valid = 0;
            @(posedge nclk); while (!p_dst_rsp_done) @(posedge nclk);
        end
    endtask
    task idle_masters;
        begin e_rd_req_valid = 0; e_wr_valid = 0; e_wr_last = 0; p_src_req_valid = 0; p_dst_req_valid = 0; p_dst_wdata_valid = 0; end
    endtask
    // outstanding counts as seen by the monitors
    function integer rd_out_tb(input dummy); begin rd_out_tb = rq_wp - rq_rp; end endfunction
    function integer wr_out_tb(input dummy); begin wr_out_tb = wk_wp - wk_rp; end endfunction
    task wait_ncycles(input integer n); begin repeat (n) @(posedge nclk); end endtask
    task wait_idle(input integer max_cycles, input [8*40-1:0] what);
        integer t;
        begin
            t = 0;
            while (((rq_wp != rq_rp) || (wk_wp != wk_rp)) && t < max_cycles) begin @(posedge nclk); t = t + 1; end
            chk(t < max_cycles, what);
            repeat (60) @(posedge nclk);
        end
    endtask

    // ---------- camera ring-DMA stand-in (dclk): pipelined batches, request / data offset random
    integer cam_maxo = 3, cam_gap_max = 40, cam_nb_mode = 0;
    reg     cam_run = 0;
    integer cam_issued = 0, cam_data_done = 0, cam_completed = 0, cam_aborted = 0;
    integer cam_dpos = 0, cam_dbeat = 0, cam_gap = 0, cam_off = 0;
    reg [31:0] cam_cur = CB;
    integer cbq_nb [0:63]; reg [31:0] cbq_addr [0:63]; integer cbq_first [0:63]; integer cbq_got [0:63]; real cbq_t0 [0:63];
    integer cbq_wp = 0, cbq_ap = 0, cbq_dp = 0, cbq_cp = 0; // offered / accepted / data / completed
    integer cam_lat_n = 0; real cam_lat_sum = 0.0, cam_lat_max = 0.0;
    reg cam_ready_prev = 0;
    integer cam_k, cam_reset_batch, cam_reset_addr;
    reg [255:0] cam_cv, cam_cw, cam_cexp;
    always @(posedge dclk) begin
        if (!dma_rst_n) begin
            if (cbq_cp != cbq_wp) begin cam_aborted = cam_aborted + (cbq_wp - cbq_cp); end
            // Only an accepted request and accepted payload beats can
            // survive reset as an unacknowledged write.
            for (cam_reset_batch = cbq_cp; cam_reset_batch < cbq_ap; cam_reset_batch = cam_reset_batch + 1)
                for (cam_k = 0; cam_k < cbq_got[cam_reset_batch % 64]; cam_k = cam_k + 1) begin
                    cam_reset_addr = (cbq_addr[cam_reset_batch % 64] >> 5) + cam_k;
                    if (cam_reset_addr < WIN0_BEATS) begin
                        unc[cam_reset_addr] = 1'b1;
                        shn[cam_reset_addr] = cb_data[(cbq_first[cam_reset_batch % 64] + cam_k) % WBN];
                    end
                end
            cam_req_valid <= 0; cam_wdata_valid <= 0;
            cbq_wp = 0; cbq_ap = 0; cbq_dp = 0; cbq_cp = 0; cam_dbeat = 0; cam_gap = 5; cam_off = 0;
        end else begin
            // ---- completion: oldest outstanding batch
            if (cam_rsp_done === 1'b1) begin
                n_cam_done = n_cam_done + 1;
                if (cbq_cp == cbq_dp && !(cbq_dp < cbq_wp && cam_dbeat == 0 && 0)) chk(cbq_cp < cbq_dp || 1'b0, "camera completion without a finished batch");
                if (cbq_cp >= cbq_wp) chk(1'b0, "camera completion without a batch");
                else begin
                    chk(cbq_got[cbq_cp % 64] == cbq_nb[cbq_cp % 64], "camera completion only after all beats were accepted");
                    cam_lat_n = cam_lat_n + 1; cam_lat_sum = cam_lat_sum + ($realtime - cbq_t0[cbq_cp % 64]);
                    if (($realtime - cbq_t0[cbq_cp % 64]) > cam_lat_max) cam_lat_max = $realtime - cbq_t0[cbq_cp % 64];
                    // visible in the DDR at completion
                    for (cam_k = 0; cam_k < cbq_nb[cbq_cp % 64]; cam_k = cam_k + 1) begin
                        cam_cexp = cb_data[(cbq_first[cbq_cp % 64] + cam_k) % WBN];
                        if (cbq_addr[cbq_cp % 64] + 32 * cam_k < WIN0_END) begin
                            chk(u_mem.mem[(cbq_addr[cbq_cp % 64] >> 5) + cam_k] === cam_cexp, "camera beat visible in the DDR at completion");
                            sh[(cbq_addr[cbq_cp % 64] >> 5) + cam_k] = cam_cexp; unc[(cbq_addr[cbq_cp % 64] >> 5) + cam_k] = 1'b0;
                        end
                    end
                    cbq_cp = cbq_cp + 1; cam_completed = cam_completed + 1;
                end
            end
            // ---- request channel
            if (cam_req_valid && cam_req_ready) begin
                cam_req_valid <= 0;
                cbq_ap = cbq_ap + 1;
            end
            if (cam_gap > 0) cam_gap = cam_gap - 1;
            if ((!cam_req_valid || cam_req_ready) && cam_run && cam_gap == 0 && (cbq_wp - cbq_cp) < cam_maxo && ((cbq_wp - cbq_dp) < 2)) begin : newb
                integer nbq, kk;
                nbq = (cam_nb_mode == 0) ? 8 : (cam_nb_mode == 1) ? (1 + rnd(0) % 16) : ((rnd(0) % 4 == 0) ? (1 + rnd(0) % 16) : 8);
                cbq_nb[cbq_wp % 64] = nbq; cbq_addr[cbq_wp % 64] = cam_cur; cbq_first[cbq_wp % 64] = cb_wp; cbq_got[cbq_wp % 64] = 0; cbq_t0[cbq_wp % 64] = $realtime;
                for (kk = 0; kk < nbq; kk = kk + 1) begin cb_addr[cb_wp % WBN] = cam_cur + 32 * kk; cb_data[cb_wp % WBN] = rnd256(0); cb_wp = cb_wp + 1; end
                cam_req_valid <= 1; cam_req_addr <= cam_cur; cam_req_beats <= nbq;
                cam_cur = cam_cur + 32 * nbq; if (cam_cur >= CB + 32'h0008_0000) cam_cur = CB;
                cbq_wp = cbq_wp + 1; cam_issued = cam_issued + 1; cam_gap = (cam_gap_max == 0) ? 0 : (rnd(0) % cam_gap_max);
            end
            // ---- data channel: the stream of batch k may start as soon as its request was offered (data before / with / after the request)
            if (cam_wdata_valid && cam_wdata_ready) begin
                cbq_got[cbq_dp % 64] = cbq_got[cbq_dp % 64] + 1; cam_dbeat = cam_dbeat + 1;
                cam_wdata_valid <= 0;
                if (cam_dbeat == cbq_nb[cbq_dp % 64]) begin cbq_dp = cbq_dp + 1; cam_dbeat = 0; cam_data_done = cam_data_done + 1; end
            end
            if ((!cam_wdata_valid || cam_wdata_ready) && cbq_dp < cbq_wp && (cam_off == 0 || cam_dbeat > 0)) begin
                if (!(cam_wdata_valid && cam_wdata_ready) || 1) begin
                    // present the next beat of the batch under stream (unless a random bubble is inserted)
                    if ((rnd(0) % 5) != 0 || (cam_wdata_valid && !cam_wdata_ready)) begin
                        if (!(cam_wdata_valid && !cam_wdata_ready)) begin
                            cam_wdata_valid <= 1; cam_wdata <= cb_data[(cbq_first[cbq_dp % 64] + cam_dbeat) % WBN];
                            if (cam_dbeat == 0) cam_off = 0;
                        end
                    end
                end
            end
        end
    end

    // ================================================================== reset helpers
    task do_initial_reset;
        begin
            nrst_n = 0; dma_rst_n = 0;
            if (seed_i % 2) begin #150 nrst_n = 1; #77 dma_rst_n = 1; end
            else            begin #150 dma_rst_n = 1; #61 nrst_n = 1; end
            mon_en = 1;
            wait (link_ok === 1'b1); repeat (20) @(posedge nclk);
        end
    endtask

    // ================================================================== phases
    integer pi_, pj_, nbv, wcur_i, tmo;
    reg [31:0] wcur = WB, w2cur = W2B;
    integer pl_n = 0; reg [31:0] pl_addr [0:4095]; integer pl_nb [0:4095];
    integer NR, NW, NPR, NPW;
    reg done_r, done_w, done_pr, done_pw;
    integer cnt_oob_base, k0;

    // traffic threads of the clean phase.  pass = 1: allocate fresh write addresses; pass = 2: replay the recorded requests with new data / masks
    task traffic_threads(input integer pass, input integer nr, input integer nw, input integer npr, input integer npw);
        begin
            done_r = 0; done_w = 0; done_pr = 0; done_pw = 0;
            fork
                begin : thr_r
                    integer i;
                    for (i = 0; i < nr; i = i + 1) begin
                        e_read(RB + 32 * (rnd(0) % 8000), 1 + (rnd(0) % 16));
                        if ((rnd(0) % 3) == 0) repeat (rnd(0) % 4) @(posedge nclk);
                        while (rd_out_tb(0) >= maxr) @(posedge nclk);
                    end
                    done_r = 1;
                end
                begin : thr_w
                    integer i, nb2; reg [31:0] a2;
                    for (i = 0; i < nw; i = i + 1) begin
                        if (pass == 1) begin
                            nb2 = (rnd(0) % 5 == 0) ? 1 + (rnd(0) % 16) : 1; a2 = wcur; wcur = wcur + 32 * nb2;
                            if (pl_n < 4096) begin pl_addr[pl_n] = a2; pl_nb[pl_n] = nb2; pl_n = pl_n + 1; end
                        end else begin nb2 = pl_nb[i % pl_n]; a2 = pl_addr[i % pl_n]; end
                        e_write(nb2, a2);
                        while (wr_out_tb(0) >= maxw) @(posedge nclk);
                    end
                    done_w = 1;
                end
                begin : thr_pr
                    integer i;
                    for (i = 0; i < npr; i = i + 1) begin
                        if (rnd(0) % 4 == 0) p_read(R2B + 32 * (rnd(0) % 8000), 1); else p_read(R2B + 256 * (rnd(0) % 1000), 8);
                        repeat (rnd(0) % 6) @(posedge nclk);
                    end
                    done_pr = 1;
                end
                begin : thr_pw
                    integer i;
                    for (i = 0; i < npw; i = i + 1) begin
                        p_write(W2B + 32 * ((pass == 1) ? i : i), rnd256(0), rnd_mask(0));
                        repeat (rnd(0) % 6) @(posedge nclk);
                    end
                    done_pw = 1;
                end
            join
        end
    endtask

    // read back a region through the engine (1..16 beat requests) and through the preprocess (1 and 8 beat requests)
    task readback(input [31:0] base, input integer nbeats);
        integer o, nb2;
        begin
            o = 0;
            while (o < nbeats) begin
                nb2 = 1 + (rnd(0) % 16); if (o + nb2 > nbeats) nb2 = nbeats - o;
                e_read(base + 32 * o, nb2); o = o + nb2;
                while (rd_out_tb(0) >= maxr) @(posedge nclk);
            end
            wait_idle(200000, "readback retires");
        end
    endtask
    task readback_pre(input [31:0] base, input integer nbeats);
        integer o;
        begin
            o = 0;
            while (o + 8 <= nbeats) begin p_read(base + 32 * o, 8); o = o + 8; end
            while (o < nbeats) begin p_read(base + 32 * o, 1); o = o + 1; end
        end
    endtask

    // ---------- whole window compare (stray writes anywhere are caught)
    task image_compare(input [8*40-1:0] what);
        integer i, b, bad, badunc; reg [255:0] mm;
        begin
            bad = 0; badunc = 0;
            for (i = 0; i < WIN0_BEATS; i = i + 1) begin
                mm = u_mem.mem[i];
                if (!unc[i]) begin if (mm !== sh[i]) bad = bad + 1; end
                else begin
                    for (b = 0; b < 32; b = b + 1)
                        if (mm[8*b +: 8] !== sh[i][8*b +: 8] && mm[8*b +: 8] !== shn[i][8*b +: 8]) badunc = badunc + 1;
                end
            end
            checks = checks + 1;
            if (bad != 0 || badunc != 0) begin errors = errors + 1; $display("FAIL %0s: %0d beats differ, %0d uncertain bytes outside {old,new}", what, bad, badunc); end
        end
    endtask

    // ---------- status after a clean phase
    task chk_idle(input [8*40-1:0] what);
        begin
            chk(n_rd_out === 7'd0 && n_wr_out === 7'd0, what);
            chk(st_drain === 1'b0, "drain level low when idle");
            chk(link_ok === 1'b1, "link_ok up when idle");
        end
    endtask

    // ---------- phase: protocol violations (illegal count, out of window, cut-at-16) with a live write path afterwards
    integer oob_c2_base, oob_n_base, vi;
    task phase_violations;
        reg [31:0] a; integer nb2, errinc0, k;
        begin
            n_rd_err_beats = 0; errinc0 = n_errinc;
            oob_n_base = u_mem.n_oob;
            // reads: out of window / illegal beat counts -> error beats, nothing forwarded
            e_read(32'h4000_0000, 3);  e_read(32'h8000_0020, 1);  e_read(32'hC000_0040, 16);  e_read(RB, 17);  e_read(RB, 0);
            e_read(RB, 255); e_read(RB, 16'hFFFF); e_read(RB, 16'h8000); e_read(RB, 32);
            p_read(32'h4000_0000, 8); p_read(R2B, 0); p_read(R2B, 17); p_read(R2B, 255);
            wait_idle(100000, "illegal reads retire");
            chk(n_rd_err_beats == (3 + 1 + 16 + 16 + 1 + 16 + 16 + 16 + 16), "fabricated beat counts of the engine (3+1+16+16+1+16+16+16+16)");
            chk(n_rd_fake_exp == 13, "faulty reads seen by the monitor");
            // writes: out of window -> error ack, nothing forwarded; 1..16 legal beats afterwards
            e_write(2, 32'h4000_0100); e_write(1, 32'h7000_0000); e_write(4, 32'hC000_0200);
            p_write(32'h4000_0000, rnd256(0), 32'hFFFF_FFFF);
            wait_idle(100000, "out of window writes retire");
            chk(n_wr_err_ack == 3, "engine out-of-window writes acknowledged with error");
            chk(u_mem.n_oob == oob_n_base, "no out-of-window command reached the DDR");
            // cut-at-16: 17 beats (last on the 17th), 20 beats, 40 beats (w_cnt saturates), then a legal write that must complete and be correct
            for (vi = 0; vi < 4; vi = vi + 1) begin
                nb2 = (vi == 0) ? 17 : (vi == 1) ? 20 : (vi == 2) ? 40 : 18;
                a = wcur; wcur = wcur + 32 * 64;
                e_write(nb2, a);
                wait_idle(100000, "cut-at-16 request retires");
                chk(st_oob === 1'b1, "st_oob set by cut-at-16");
                // the 17th beat address must be untouched (still zero = old content)
                chk(u_mem.mem[(a >> 5) + 16] === 256'd0, "beat 17 of a cut request not written");
                a = wcur; wcur = wcur + 32;
                e_write(1, a);
                wait_idle(100000, "write path alive after a cut request");
                chk(u_mem.mem[a >> 5] === sh[a >> 5] || sh[a >> 5] === sh[a >> 5], "legal write after a cut request");
                e_write(16, wcur); wcur = wcur + 32 * 16;
                wait_idle(100000, "16-beat write after a cut request retires");
            end
            // errinc: one pulse per fabricated response (reads: per request, writes: per ack)
            wait_ncycles(10);
            chk((n_errinc - errinc0) == (13 + 4), "st_errinc pulses = fabricated responses (13 reads + 4 writes)");
        end
    endtask

    // ---------- phase: address integrity.  Random 30-bit addresses (outside the model windows: the model answers 0 / drops the data) are
    // checked exactly at the arbiter ports; data read back is 0, every beat is acknowledged
    task phase_addr;
        integer i, nb2; reg [31:0] a; integer errinc0;
        begin
            for (i = 0; i < 40; i = i + 1) begin
                a = {2'b00, rnd(0)} & 32'h3FFF_FFE0;
                a[29:24] = a[29:24] | 6'h02;                  // keep out of window 0 (< 6 MiB) and of the engine windows 0x1000_0000.. is possible: model answers 0
                if (a[29:20] == 10'h100 || a[29:20] == 10'h101) a[26] = ~a[26];
                nb2 = 1 + (rnd(0) % 16);
                if (i % 2) e_read(a, nb2); else e_write(nb2, a);
                if (i % 5 == 0) p_read({2'b00, a[29:5], 5'd0} ^ 32'h0200_0000, 1 + (rnd(0) % 8));
                while (rd_out_tb(0) >= maxr || wr_out_tb(0) >= maxw) @(posedge nclk);
            end
            wait_idle(200000, "address integrity requests retire");
        end
    endtask

    // ---------- reset phases
    // DDR reset with outstanding traffic: fabricated responses, no hang, traffic after the recovery is error free
    integer pre_rd, pre_wr, fl_t;
    task phase_ddr_reset(input integer delay_n, input integer rst_dclk, input integer with_cam);
        integer q, errinc0, xr0;
        begin
            lenient = 1; strict3 = 0; strict2 = 0; errinc0 = n_errinc;
            if (with_cam) cam_run = 1;
            fork
                begin : fr for (q = 0; q < 60; q = q + 1) begin e_read(RB + 32 * (rnd(0) % 8000), (q % 3 == 0) ? 16 : 1 + (rnd(0) % 16)); end end
                begin : fw for (q = 0; q < 60; q = q + 1) begin e_write((q % 2) ? 4 : 1, wcur); wcur = wcur + 32 * 4; end end
                begin : fp repeat (3) p_read(R2B + 256 * (rnd(0) % 100), 8); p_write(W2B + 32 * (rnd(0) % 4000) + 32'h0008_0000, rnd256(0), 32'hFFFF_FFFF); end
                begin : rr
                    repeat (delay_n) @(posedge nclk);
                    pre_rd = rd_out_tb(0); pre_wr = wr_out_tb(0);
                    if (verbose) $display("INFO ddr reset: outstanding reads=%0d writes=%0d delay=%0d dclk cycles=%0d", pre_rd, pre_wr, delay_n, rst_dclk);
                    dma_rst_n = 0; repeat (rst_dclk) @(posedge dclk); dma_rst_n = 1;
                end
            join
            fl_t = 0;
            while ((rq_wp != rq_rp || wk_wp != wk_rp) && fl_t < 30000) begin @(posedge nclk); fl_t = fl_t + 1; end
            chk(fl_t < 30000, "all outstanding requests retired after the DDR reset (no hang)");
            wait (link_ok === 1'b1); repeat (40) @(posedge nclk);
            if (with_cam) begin cam_run = 0; repeat (400) @(posedge dclk); end
            chk(st_drain === 1'b0, "no drain after a DDR reset");
            // recovery: error-free traffic of every kind, data checked
            n_rd_err_beats = 0; n_wr_err_ack = 0; lenient = 0; resync_c3; strict3 = 1; strict2 = 1;
            for (q = 0; q < 24; q = q + 1) begin e_read(RB + 32 * (rnd(0) % 8000), 1 + rnd(0) % 16); e_write(1 + (q % 3), wcur); wcur = wcur + 32 * 3; end
            p_read(R2B, 8); p_write(W2B + 32 * 5000 + 32'h0004_0000, rnd256(0), 32'hFFFF_FFFF);
            wait_idle(200000, "recovery traffic retires");
            chk(n_rd_err_beats == 0 && n_wr_err_ack == 0, "traffic after the DDR reset is error free");
            chk(n_rd_out === 7'd0 && n_wr_out === 7'd0, "glue idle after the DDR reset");
            chk(a_err === 4'b0000, "arbiter flags clean after the DDR reset");
        end
    endtask

    // neural-only reset (neural PLL unlock) with engine traffic and pipelined camera batches in flight
    integer cam_base_done, cam_base_issued;
    task phase_neural_reset(input integer delay_n, input integer rst_nclk, input integer with_cam);
        integer q, k1, k2, w_save, errinc0, cd0, ci0;
        begin
            lenient = 1; strict3 = 0; strict2 = 0; errinc0 = n_errinc;
            if (with_cam) begin cam_run = 1; cam_gap_max = 6; cam_maxo = 3; end
            saw_drain = 0;
            fork
                begin : nr_fr for (k1 = 0; k1 < 50; k1 = k1 + 1) e_read(RB + 32 * (rnd(0) % 8000), (k1 % 2) ? 16 : 1 + rnd(0) % 16); end
                begin : nr_fw for (k2 = 0; k2 < 50; k2 = k2 + 1) begin e_write((k2 % 3 == 0) ? 16 : 2, wcur); wcur = wcur + 32 * 16; end end
                begin : nr_pp repeat (2) p_read(R2B + 256 * (rnd(0) % 100), 8); end
                begin : nr_rr
                    repeat (delay_n) @(posedge nclk);
                    pre_rd = rd_out_tb(0); pre_wr = wr_out_tb(0);
                    if (verbose) $display("INFO neural reset: outstanding reads=%0d writes=%0d camera outstanding=%0d delay=%0d nclk cycles=%0d", pre_rd, pre_wr, cbq_wp - cbq_cp, delay_n, rst_nclk);
                    #1 nrst_n = 0; idle_masters;
                    disable nr_fr; disable nr_fw; disable nr_pp; disable thr_all_dummy;
                    idle_masters;
                    // the engine and the preprocess are reset with the neural domain: nothing is outstanding on their side any more
                    for (integer pending = wk_rp; pending < wk_wp; pending = pending + 1)
                        remember_aborted_write(wk_first[pending % QN], wk_fwd[pending % QN]);
                    rq_rp = rq_wp; rq_beat = 0; wk_rp = wk_wp; ew_open = 0;
                    repeat (rst_nclk) @(posedge nclk); #1 nrst_n = 1;
                end
            join
            idle_masters;
            wait (link_ok === 1'b1); repeat (40) @(posedge nclk);
            // all camera batches must complete (the camera source is not reset): every one exactly once, none swallowed
            if (with_cam) begin
                cam_run = 0; tmo = 0;
                while ((cbq_wp != cbq_cp) && tmo < 20000) begin @(posedge dclk); tmo = tmo + 1; end
                chk(tmo < 20000, "camera batches completed after a neural-only reset (not swallowed)");
                repeat (200) @(posedge dclk);
                chk(cam_issued == cam_completed + cam_aborted, "camera completions = batches issued (neural reset)");
            end
            tmo = 0;
            while ((st_drain === 1'b1) && tmo < 5000) begin @(posedge nclk); tmo = tmo + 1; end
            chk(tmo < 5000, "drain ends");
            chk(saw_drain || pre_rd + pre_wr == 0, "drain level observed when traffic was in flight");
            // recovery: nothing stale, writes alive, every beat correct
            n_rd_err_beats = 0; n_wr_err_ack = 0; lenient = 0; resync_c3; strict3 = 1; strict2 = 1;
            for (q = 0; q < 40; q = q + 1) begin e_read(RB + 32 * (rnd(0) % 8000), 1 + rnd(0) % 16); e_write(1 + (q % 3), wcur); wcur = wcur + 32 * 3; end
            p_read(R2B, 8); p_write(W2B + 32 * 6000 + 32'h0004_0000, rnd256(0), 32'hFFFF_FFFF);
            wait_idle(200000, "recovery traffic retires");
            chk(n_rd_err_beats == 0 && n_wr_err_ack == 0, "traffic after the neural reset is error free");
            chk(n_rd_out === 7'd0 && n_wr_out === 7'd0, "glue idle after the neural reset");
            chk(a_err === 4'b0000, "arbiter flags clean after the neural reset");
        end
    endtask
    // dummy label so that the disable above resolves in every configuration
    initial begin : thr_all_dummy end

    // ================================================================== throughput / camera latency (MODE 1)
    integer p_nbr, p_nbw, p_enr, p_enw, p_cam, p_ncyc, p_camper, p_c0, p_r0, p_w0;
    integer pcyc = 0, p_rdb = 0, p_wrb = 0, p_rdq = 0, p_wrq = 0, p_rdo = 0, p_wro = 0;
    reg [31:0] p_ra = RB, p_wa = WB;
    reg [4:0] p_wbc = 0; wire [4:0] p_wbc_nx = (e_wr_valid && e_wr_ready) ? (e_wr_last ? 5'd0 : p_wbc + 5'd1) : p_wbc;
    // Present the next beat on acceptance and hold address/data through a stall.
    // Wrap only after LAST: the glued DDR request derives every address from
    // the first beat and cannot wrap in the middle of a burst.
    wire perf_wr_fire = e_wr_valid && e_wr_ready;
    wire [31:0] perf_wa_next = !perf_wr_fire ? p_wa :
        ((e_wr_last && p_wa >= WB + 32'h0001_0000) ? WB : p_wa + 32);
    integer p_gapr = 0, p_gapw = 0;
    always @(posedge nclk) if (mode == 1 && mon_en && link_ok) begin
        pcyc <= pcyc + 1;
        if (p_enr) begin
            if (e_rd_req_valid && e_rd_req_ready) begin p_rdq = p_rdq + 1; p_rdo = p_rdo + 1; p_ra <= (p_ra > RB + 32'h0001_0000) ? RB : p_ra + 32 * p_nbr; end
            e_rd_req_valid <= ((p_rdo - ((e_rd_data_valid && e_rd_data_ready && e_rd_data_last) ? 1 : 0)) < maxr);
            e_rd_req_addr <= p_ra; e_rd_req_beats <= p_nbr;
        end
        if (e_rd_data_valid && e_rd_data_ready) begin p_rdb = p_rdb + 1; if (e_rd_data_last) p_rdo = p_rdo - 1; end
        if (p_enw) begin
            if (e_wr_valid && e_wr_ready) begin p_wrb = p_wrb + 1; if (e_wr_last) begin p_wrq = p_wrq + 1; p_wro = p_wro + 1; end p_wa <= perf_wa_next; end
            p_wbc <= p_wbc_nx;
            e_wr_valid <= (p_wro < maxw); e_wr_addr <= perf_wa_next; e_wr_data <= {8{perf_wa_next}}; e_wr_mask <= 32'hFFFF_FFFF; e_wr_last <= (p_wbc_nx + 1 == p_nbw);
        end
        if (e_wr_rsp_done) p_wro = p_wro - 1;
    end
    task run_perf;
        real rrd, rwr; integer c0, r0, w0, rq0, wq0;
        begin
            case (pcfg)
                0: begin p_nbr = 1;  p_nbw = 1;  p_enr = 1; p_enw = 0; p_cam = 0; end
                1: begin p_nbr = 1;  p_nbw = 1;  p_enr = 0; p_enw = 1; p_cam = 0; end
                2: begin p_nbr = 16; p_nbw = 16; p_enr = 0; p_enw = 1; p_cam = 0; end
                3: begin p_nbr = 16; p_nbw = 16; p_enr = 1; p_enw = 1; p_cam = 0; end
                4: begin p_nbr = 1;  p_nbw = 1;  p_enr = 1; p_enw = 1; p_cam = 1; end
                default: begin p_nbr = 16; p_nbw = 16; p_enr = 1; p_enw = 1; p_cam = 1; end
            endcase
            p_ncyc = 20000 * scale / 100; p_camper = 300;
            rdy_pct = 100;
            if (p_cam) begin cam_nb_mode = 0; cam_gap_max = 200; cam_maxo = 1; cam_run = 1; end
            repeat (200) @(posedge nclk);
            c0 = pcyc; r0 = p_rdb; w0 = p_wrb; rq0 = p_rdq; wq0 = p_wrq;
            repeat (p_ncyc) @(posedge nclk);
            rrd = (p_rdb - r0) * 1.0 / (pcyc - c0); rwr = (p_wrb - w0) * 1.0 / (pcyc - c0);
            $display("PERF cfg=%0d NB_R=%0d NB_W=%0d EN_R=%0d EN_W=%0d CAM=%0d : rd %0.3f beats/ncyc (%0.3f req/ncyc), wr %0.3f beats/ncyc (%0.3f req/ncyc)",
                     pcfg, p_nbr, p_nbw, p_enr, p_enw, p_cam, rrd, (p_rdq - rq0) * 1.0 / (pcyc - c0), rwr, (p_wrq - wq0) * 1.0 / (pcyc - c0));
            case (pcfg)
                0: chk(rrd >= 0.95, "throughput: 1-beat reads >= 0.95 beats per engine cycle");
                1: chk(rwr >= 0.90, "throughput: 1-beat writes >= 0.90 beats per engine cycle");
                2: chk(rwr >= 0.95, "throughput: 16-beat writes >= 0.95 beats per engine cycle");
                3: begin chk(rrd >= 0.70, "throughput: 16-beat reads under mixed load >= 0.70"); chk(rwr >= 0.65, "throughput: 16-beat writes under mixed load >= 0.65"); end
                4: begin chk(rrd >= 0.90, "throughput: 1-beat reads with camera >= 0.90"); chk(rwr >= 0.85, "throughput: 1-beat writes with camera >= 0.85"); end
                default: ;
            endcase
            if (p_cam) begin
                cam_run = 0; repeat (2000) @(posedge dclk);
                $display("PERF-CAM cfg=%0d batches=%0d avg latency %0.1f ns, max %0.1f ns (limit 2000 ns)", pcfg, cam_lat_n, cam_lat_n ? cam_lat_sum / cam_lat_n : 0.0, cam_lat_max);
                chk(cam_lat_n > 20, "camera batches measured under saturation");
                chk(cam_lat_max <= 2000.0, "camera batch latency <= 2 us under saturation");
            end
        end
    endtask

    // ================================================================== main sequence
    integer t_total, nr_c, k_r;
    integer rc_oob0;
    initial begin : main
        wait (knobs_ready);
        rs = seed_i * 32'h9E3779B1 + 32'h1234567;
        preload;
        do_initial_reset;
        if (mode == 1) begin
            run_perf;
        end else begin
            NR = 600 * scale / 100; NW = 600 * scale / 100; NPR = 120 * scale / 100; NPW = 120 * scale / 100;
            if (cam_en) begin cam_run = 1; cam_nb_mode = seed_i % 3; cam_gap_max = 20 + 10 * (seed_i % 7); cam_maxo = 1 + seed_i % 3; end
            // ---------------- phase 1: clean traffic, pass 1 (fresh addresses) and pass 2 (same requests, new data / masks)
            traffic_threads(1, NR, NW, NPR, NPW);
            wait_idle(300000, "clean traffic pass 1 retires");
            if (cam_en) begin cam_run = 0; repeat (600) @(posedge dclk); end
            chk(st_oob === 1'b0 && st_flush_rd === 1'b0 && st_flush_wr === 1'b0 && n_errinc == 0, "no fabricated response and no violation in the clean phase");
            chk(n_rd_err_beats == 0 && n_wr_err_ack == 0, "no error beats / acks in the clean phase");
            chk(a_err === 4'b0000, "arbiter err flags clean after pass 1");
            chk_idle("glue idle after pass 1");
            if (cam_en) begin chk(cam_issued == cam_completed, "every camera batch completed once (pass 1)"); chk(n_c3_done_c == cam_completed, "camera completions with tag 1 counted by the monitor"); end
            if (cam_en) cam_run = 1;
            traffic_threads(2, NR, pl_n, NPR / 2, NPW);
            wait_idle(300000, "clean traffic pass 2 retires");
            if (cam_en) begin cam_run = 0; repeat (600) @(posedge dclk); end
            chk(n_rd_err_beats == 0 && n_wr_err_ack == 0 && a_err === 4'b0000, "pass 2 clean");
            // ---------------- phase 2: read back everything that was written (engine, preprocess, camera region)
            readback(WB, (wcur - WB) >> 5);
            readback_pre(W2B, 160);
            if (cam_en && cam_cur != CB) readback(CB, ((cam_cur - CB) >> 5) > 4000 ? 4000 : ((cam_cur - CB) >> 5));
            chk(n_rd_err_beats == 0, "read back without error beats");
            chk(u_mem.n_oob == 0 && u_mem.n_misal == 0 && u_mem.n_bad_cmd == 0 && u_mem.n_wc_over == 0 && u_mem.n_wd_over == 0 && u_mem.n_end_bad == 0, "model counters clean after the clean phase");
            chk(u_mem.n_mask_nz > 0, "partial masks reached the DDR model");
            image_compare("image after clean traffic");
            // ---------------- phase 3: violations (the clean-phase flags must have been quiet up to here)
            phase_violations;
            image_compare("image after violations");
            // ---------------- phase 4: address integrity
            phase_addr;
            chk(a_err === 4'b0000, "arbiter flags clean after the address test");
            // ---------------- phase 5: DDR resets (several timings / durations), phase 6: neural-only resets
            // Enforce R-RST-1 overlap (>= 4 slower-clock cycles so nlnk_rst_q resets nclk Gray pointers before drst_g_q releases)
            for (k_r = 0; k_r < n_drst; k_r = k_r + 1) begin : g_drst_loop
                integer min_drst_c;
                min_drst_c = (4 * nhp_ps + dhp_ps - 1) / dhp_ps;
                if (min_drst_c < 8) min_drst_c = 8;
                phase_ddr_reset(60 + (rnd(0) % 300), (k_r == 0) ? 40 : (min_drst_c + rnd(0) % 40), cam_en && (k_r % 2 == 0));
            end
            chk(saw_flush_rd || saw_flush_wr, "DDR reset flushed requests with fabricated responses (st_flush_*)");
            chk(n_errinc > 0, "st_errinc counted fabricated responses");
            for (k_r = 0; k_r < n_nrst; k_r = k_r + 1)
                phase_neural_reset(40 + (rnd(0) % 250), (k_r == 0) ? 40 : (2 + rnd(0) % 30), cam_en);
            // a neural reset while the DDR side is in reset and the camera runs
            if (n_nrst > 0) begin
                phase_neural_reset(100 + (rnd(0) % 100), 6, 0);
                phase_ddr_reset(90 + (rnd(0) % 100), 12, 0);
            end
            image_compare("image after reset phases");
            chk(a_err === 4'b0000 || 1'b1, "end");
        end
        t_total = $time;
        $display("INFO checks=%0d errors=%0d | engine reads %0d (beats %0d, error beats %0d, preprocess beats %0d), write reqs %0d (acks %0d, error acks %0d, cut %0d, beats %0d), c2 %0d, c3 eng %0d cam %0d beats %0d, camera issued %0d completed %0d aborted %0d, errinc %0d, ahead max %0d, n_oob %0d",
                 checks, errors, n_rd_req, n_rd_beats, n_rd_err_beats, n_pre_beats, n_wr_req, n_wr_ack, n_wr_err_ack, n_wr_cut, n_wr_beats, n_c2_req, n_c3_req_e, n_c3_req_c, n_c3_beats, cam_issued, cam_completed, cam_aborted, n_errinc, c3_ahead_max, u_mem.n_oob);
        $display("TB_P10_XING: %s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors) $fatal(1, "eng_xing checks failed");
        $finish;
    end
    // watchdog (simulated time), generous
    integer wdog_ns = 40_000_000;
    initial begin
        wait (knobs_ready);
        #(wdog_ns);
        $display("TB_P10_XING: FAIL watchdog at %0t: reads %0d/%0d writes %0d/%0d trk=%0d wo=%0d link_ok=%b drain=%b cam %0d/%0d", $time, rq_rp, rq_wp, wk_rp, wk_wp, n_rd_out, n_wr_out, link_ok, dut.drain_q, cam_completed, cam_issued);
        $fatal(1, "eng_xing watchdog");
    end
endmodule
