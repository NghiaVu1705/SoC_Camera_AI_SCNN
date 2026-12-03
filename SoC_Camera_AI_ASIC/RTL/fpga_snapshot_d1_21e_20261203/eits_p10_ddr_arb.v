// eits_p10_ddr_arb - 5-client DDR3 native-UI arbiter (P10, CR-P0-12 / P8-03b,d).
//
// Native UI contract (Spec App. D.6, normative):
//   cmd 3'b000 = write, 3'b001 = read; mi_addr = byte address >> 2 (29 bit,
//   beat aligned: mi_addr[2:0] = 0); mi_wr_data_mask bit = 1 means "byte not
//   written"; one 256-bit beat per command; write data is a separate handshake
//   and may arrive before, with, or after its command.  mi_burst is held 1.
//   Byte address bit 31 is not representable in the 29-bit field and is dropped.
//
// Clients (fixed roles):
//   0 VFB display read    isochronous, absolute priority 1, read only, no
//                         response back-pressure (data is passed straight through)
//   1 VFB camera write    isochronous, absolute priority 2, write only
//   2 engine read         best effort, read only, response FIFO (RSP2_AW)
//   3 engine write        best effort, write only
//   4 CPU                 best effort lowest, read/write, response FIFO (RSP4_AW),
//                         forced above 2/3 after STARVE cycles of waiting
// req_write is honoured for client 4 only; clients 0/2 always read and 1/3
// always write.  Clients 2/3 alternate (round robin) at request granularity; a
// best-effort burst keeps the grant for at most LOCK_MAX consecutive beats and
// is always pre-empted per beat by clients 0/1.
//
// Client protocol
//   request : req_valid/req_ready with addr (byte, bits [4:0] ignored), beats
//             (1..255, 0 = 1), tag.  A request is split into single-beat
//             native commands (address += 32 B per beat).  Several requests
//             can be queued (one active + one waiting per client).
//   write   : wdata_valid/wdata_ready, wmask is a BYTE ENABLE (1 = write); the
//             arbiter converts it to the native mask.  Beats are consumed in
//             order; a beat is only granted when its data is already staged
//             (2-entry buffer per client), so a late client never blocks the
//             others.  Data may be presented before or after the request.
//   read    : rdata_valid/rdata_ready/rdata/rdata_last/rdata_tag; beats of one
//             request arrive in order.  Client 0 has no ready (it must accept in
//             the cycle rdata_valid is high; the VFB does).  Clients 2/4 may
//             hold rdata_ready low for any time: the arbiter reserves one
//             response-FIFO slot per read beat at grant, so the IP data can
//             never overflow and other clients are never blocked.
//   done    : rsp_done[c]/rsp_tag[c] pulse once per request, at least one cycle
//             after its last beat: for reads after the last beat was taken, for
//             writes after the native command AND data of the last beat were
//             both accepted by the IP.  A read granted after a write to the same
//             beat returns the written data (RAW ordering is enforced here).
//
// Pipeline: request context (eits_p10_ddr_ctx) -> G stage (arbitration, one
// beat per cycle) -> P stage (push to command queue / data queue / route queue,
// write-staging pop) -> IP-facing output registers.  Every inter-module
// handshake is registered or a short function of registers; the resource
// checks of the grant cone (queue room, response credit, client-4 fence,
// starvation, burst lock) are registered flags computed from next-state values.
module eits_p10_ddr_arb #(
    parameter integer RSP2_AW  = 5,        // client-2 response FIFO = 2**RSP2_AW beats
    parameter integer RSP4_AW  = 5,        // client-4 response FIFO = 2**RSP4_AW beats
    parameter integer RQ_AW    = 6,        // in-order route queue = 2**RQ_AW outstanding reads
    parameter [7:0]   STARVE   = 8'd32,    // cycles an eligible CPU request may wait
    parameter [7:0]   LOCK_MAX = 8'd8,     // max consecutive beats of one best-effort burst
    parameter integer WST3_DEPTH = 2,      // client-3 write staging: 2 = full rate, 1 = folded-SDP engine/cam write
    parameter integer WST4_DEPTH = 2,      // client-4 write staging: 2 = full rate, 1 = single-beat CPU (half the area)
    parameter integer RSP4_DEPTH = 0       // client-4 response FIFO depth: 0 = 2**RSP4_AW FIFO, 1 = 1-entry holding reg
) (
    input  wire          clk,
    input  wire          rst_n,

    // ---------------- client request channels (flattened 5 x field)
    // The role of every client is fixed (see header); only req_write[4] is used, the wdata_* / wmask slices of
    // the read-only clients 0 and 2 and the rdata_ready bits of the clients without response FIFO are not.
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [4:0]    req_valid,
    output wire [4:0]    req_ready,
    input  wire [4:0]    req_write,
    input  wire [159:0]  req_addr,
    input  wire [39:0]   req_beats,
    input  wire [39:0]   req_tag,

    // ---------------- client write data (wmask = byte enable, 1 = write)
    input  wire [4:0]    wdata_valid,
    output wire [4:0]    wdata_ready,
    input  wire [1279:0] wdata,
    input  wire [159:0]  wmask,

    // ---------------- client read data
    output wire [4:0]    rdata_valid,
    input  wire [4:0]    rdata_ready,
    output wire [1279:0] rdata,
    output wire [4:0]    rdata_last,
    output wire [39:0]   rdata_tag,

    /* verilator lint_on UNUSEDSIGNAL */

    // ---------------- request completion
    output wire [4:0]    rsp_done,
    output wire [39:0]   rsp_tag,

    // ---------------- Gowin DDR3 native UI (arbiter is the master)
    output wire [2:0]    mi_cmd,
    output wire          mi_cmd_en,
    output wire [28:0]   mi_addr,
    input  wire          mi_cmd_ready,
    input  wire          mi_wr_data_rdy,
    output wire [255:0]  mi_wr_data,
    output wire          mi_wr_data_en,
    output wire          mi_wr_data_end,
    output wire [31:0]   mi_wr_data_mask,
    input  wire [255:0]  mi_rd_data,
    input  wire          mi_rd_data_valid,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire          mi_rd_data_end,
    /* verilator lint_on UNUSEDSIGNAL */
    output wire          mi_burst,

    // ---------------- status
    output wire [4:0]    busy,       // request pending or transaction outstanding
    output wire [4:0]    grant,      // beat pushed this cycle (P stage), one-hot
    output wire [39:0]   credits,    // free response slots (c0: route-queue room; c1/c3: free write-data slots)
    output wire [3:0]    err         // sticky: [0] IP data without read, [1] response FIFO overflow,
                                     //         [2] route queue overflow, [3] command/data queue overflow
);
    // command queue and write data queue have 4 entries each (see the queue-room flags below)
    localparam [RQ_AW+1:0] RQ_DW   = (1 << RQ_AW);
    localparam [8:0]       RSP2_DW = (1 << RSP2_AW);
    localparam integer     RSP4_D_I = (RSP4_DEPTH > 0) ? RSP4_DEPTH : (1 << RSP4_AW);
    localparam [8:0]       RSP4_DW  = RSP4_D_I[8:0];

    genvar gi;
    integer k;

    // ================================================================ input unflatten
    wire [31:0] in_addr [0:4];
    wire [7:0]  in_tag  [0:4];
    wire [7:0]  in_nb   [0:4];
    wire [4:0]  in_wr;
    generate
        for (gi = 0; gi < 5; gi = gi + 1) begin : g_in
            assign in_addr[gi] = req_addr[gi*32 +: 32];
            assign in_tag[gi]  = req_tag[gi*8 +: 8];
            assign in_nb[gi]   = (req_beats[gi*8 +: 8] == 8'd0) ? 8'd1 : req_beats[gi*8 +: 8];
        end
    endgenerate
    assign in_wr = {req_write[4], 1'b1, 1'b0, 1'b1, 1'b0};   // c4 free, c3 w, c2 r, c1 w, c0 r

    // ================================================================ request contexts
    /* verilator lint_off UNUSEDSIGNAL */
    wire [4:0]  cv, cwr, cst, clast, nv;            // cst[1:0]: clients 0 and 1 never use burst locking
    wire [4:0]  gsel;
    (* syn_keep = 1 *) wire [4:0] gsel_ctx;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [5*26-1:0] cad_f;                          // per-client current beat address / tag (flattened)
    wire [5*8-1:0]  ctag_f;
    generate
        for (gi = 0; gi < 5; gi = gi + 1) begin : g_ctx
            eits_p10_ddr_ctx u_ctx (
                .clk(clk), .rst_n(rst_n),
                .req_valid(req_valid[gi]), .req_ready(req_ready[gi]),
                .req_wr(in_wr[gi]), .req_ad(in_addr[gi][30:5]),
                .req_nb(in_nb[gi]), .req_tag(in_tag[gi]),
                .gsel(gsel_ctx[gi]), .cv(cv[gi]), .cwr(cwr[gi]), .cst(cst[gi]),
                .cad(cad_f[gi*26 +: 26]), .ctag(ctag_f[gi*8 +: 8]), .clast(clast[gi]), .nv(nv[gi]));
        end
    endgenerate

    // ================================================================ G stage register
    reg         gq_v, gq_wr, gq_last;
    reg  [2:0]  gq_cl;
    reg  [25:0] gq_ad;
    reg  [7:0]  gq_tag;
    (* syn_preserve = 1 *) reg [3:0] gq_c1_q, gq_c3_q, gq_c4_q;
    (* syn_preserve = 1 *) reg [3:0] gq_c1_mux_q, gq_c3_mux_q;
    (* syn_preserve = 1 *) reg       gq_c1_av_q, gq_c3_av_q, gq_c4_av_q;

    wire p_wr = gq_v & gq_wr;
    wire p_rd = gq_v & ~gq_wr;

    // ================================================================ write-data staging (clients 1, 3, 4)
    wire [287:0] wst_head1, wst_head3, wst_head4;
    wire [1:0]   wst_cnt1, wst_cnt3, wst_cnt4;
    wire         wst_rdy1, wst_rdy3, wst_rdy4;

    eits_p10_ddr_wstage #(.W(288), .VFB_CAPTURE(1)) u_wst1 (
        .clk(clk), .rst_n(rst_n),
        .wr_valid(wdata_valid[1]), .wr_ready(wst_rdy1),
        .wr_data({~wmask[1*32 +: 32], wdata[1*256 +: 256]}),
        .pop_q(gq_c1_q), .head(wst_head1), .count(wst_cnt1));
    eits_p10_ddr_wstage #(.W(288), .DEPTH(WST3_DEPTH), .SPLIT_CE(1)) u_wst3 (
        .clk(clk), .rst_n(rst_n),
        .wr_valid(wdata_valid[3]), .wr_ready(wst_rdy3),
        .wr_data({~wmask[3*32 +: 32], wdata[3*256 +: 256]}),
        .pop_q(gq_c3_q), .head(wst_head3), .count(wst_cnt3));
    eits_p10_ddr_wstage #(.W(288), .DEPTH(WST4_DEPTH), .SPLIT_CE(1)) u_wst4 (
        .clk(clk), .rst_n(rst_n),
        .wr_valid(wdata_valid[4]), .wr_ready(wst_rdy4),
        .wr_data({~wmask[4*32 +: 32], wdata[4*256 +: 256]}),
        .pop_q(gq_c4_q), .head(wst_head4), .count(wst_cnt4));

    assign wdata_ready = {wst_rdy4, wst_rdy3, 1'b0, wst_rdy1, 1'b0};

    wire [4:0] wd_av;
    assign wd_av[0] = 1'b0;
    assign wd_av[2] = 1'b0;
    assign wd_av[1] = (wst_cnt1 > {1'b0, gq_c1_av_q});
    assign wd_av[3] = (wst_cnt3 > {1'b0, gq_c3_av_q});
    assign wd_av[4] = (wst_cnt4 > {1'b0, gq_c4_av_q});

    // ================================================================ queues and IP-facing stages
    // command queue entry: {tag[7:0], last, cl[2:0], need[4:0], need_v, ad[25:0], wr}
    localparam integer CQW = 45;
    wire             cq_rd_valid;
    wire [CQW-1:0]   cq_rd_data;
    wire [2:0]       cq_level;
    wire             cq_pop;

    wire [255:0] dq_head_data;
    wire [31:0]  dq_head_mask;
    wire [25:0]  dq_head_ad;
    wire [11:0]  dq_head_info;
    wire [4:0]   dq_head_seq;
    wire [2:0]   dq_cnt;
    wire         dq_pop;
    wire         cam_hit;
    wire [4:0]   cam_seq_w;

    wire             rq_rd_valid;
    wire [11:0]      rq_rd_data;
    wire [RQ_AW:0]   rq_level;

    reg          oc_v, oc_wr;
    reg  [25:0]  oc_ad;
    reg  [11:0]  oc_info;
    reg          od_v;
    reg  [25:0]  od_ad;
    reg  [11:0]  od_info;
    reg  [4:0]   od_seq;
    reg  [4:0]   dacc_cnt;                 // write data beats accepted by the IP (mod 32)

    // ================================================================ resource checks (registered flags)
    // Every flag is computed from the next-state values of the counters it summarises, so the grant cone
    // starts at a flip-flop.  The queue-room flags are conservative by one entry: they assume that a
    // beat granted in this cycle and a beat in the P stage are not counted yet.
    reg  [8:0] used0, used2, used4;        // outstanding + buffered read beats per client
    reg        cq_ok_q, dq_ok_q, rq_ok_q;  // command / data / route queue have room for one more beat
    (* syn_preserve = 1 *) reg dq_ok_c3_q, dq_ok_c4_q; // dedicated replicas for write clients 3/4
    reg        full2_q, full4_q;           // response slots of client 2 / 4 exhausted
    reg        u4_zero_q, w4_zero_q;       // client 4 has no outstanding read / write beat
    reg        starve_hit_q, lock_ok_q;    // CPU waited >= STARVE cycles; best-effort burst below LOCK_MAX

    wire       cq_ok = cq_ok_q;
    wire       dq_ok = dq_ok_q;
    wire       rq_ok = rq_ok_q;
    wire [4:0] rsp_ok;
    assign rsp_ok[0] = 1'b1;
    assign rsp_ok[1] = 1'b0;
    assign rsp_ok[2] = ~full2_q;
    assign rsp_ok[3] = 1'b0;
    assign rsp_ok[4] = ~full4_q;

    // ================================================================ eligibility and arbitration
    // Client 4 is the only client with both directions.  A read and a write of
    // client 4 never overlap (direction fence): rsp_done is one pulse per cycle,
    // so completions of two directions must not be able to coincide.
    reg  [4:0] wcnt1, wcnt3, wcnt4;        // write beats granted but not yet completed
    wire       fence4_ok = cwr[4] ? u4_zero_q : w4_zero_q;

    wire [4:0] elig_pre;
    generate
        for (gi = 0; gi < 5; gi = gi + 1) begin : g_elig
            wire dq_ok_l = (gi == 3) ? dq_ok_c3_q : (gi == 4) ? dq_ok_c4_q : dq_ok;
            wire rd_c = cv[gi] & ~cwr[gi] & rq_ok & rsp_ok[gi];
            wire wr_c = cv[gi] &  cwr[gi] & dq_ok_l & wd_av[gi];
            if (gi == 4) begin : g_f
                assign elig_pre[gi] = (rd_c | wr_c) & fence4_ok;
            end else begin : g_nf
                assign elig_pre[gi] = (rd_c | wr_c);
            end
        end
    endgenerate

    reg  [2:0] be_last;                    // last best-effort client granted (2, 3 or 4)
    reg        pref3;                      // 1: client 3 is preferred over 2 in the next round robin
    reg  [7:0] lock_cnt;
    reg  [7:0] starve_cnt;

    // Parallelized 2-LUT grant tree with late cq_ok gating: compute priority winner from elig_pre
    // in parallel with cq_ok_q, then gate gsel_raw with cq_ok at the final LUT level (removes 4 LUT
    // levels from cq_ok_q -> gsel -> g_ctx[3]/nrem/RESET and lock_cnt/CE).
    wire [2:0] be_eq   = {(be_last == 3'd4), (be_last == 3'd3), (be_last == 3'd2)};
    wire       lk2     = be_eq[0] & cst[2] & lock_ok_q;
    wire       lk3     = be_eq[1] & cst[3] & lock_ok_q;
    wire       lk4     = be_eq[2] & cst[4] & lock_ok_q;
    wire       lp3     = lk3 | pref3;
    wire       lp2     = lk2 | ~pref3;
    wire       e01_blk   = elig_pre[0] | elig_pre[1];
    wire       e4_hi     = elig_pre[4] & (starve_hit_q | lk4);
    wire       e4_win    = elig_pre[4] & ~e01_blk & (starve_hit_q | lk4 | (~elig_pre[2] & ~elig_pre[3]));

    wire [4:0] gsel_pre = {
        e4_win,
        (~e01_blk & ~e4_hi & elig_pre[3] & (lk3 | ~(elig_pre[2] & lp2))),
        (~e01_blk & ~e4_hi & elig_pre[2] & (lk2 | ~(elig_pre[3] & lp3))),
        (~elig_pre[0] & elig_pre[1]),
        elig_pre[0]
    };
    wire [4:0] gsel_raw = {5{cq_ok}} & gsel_pre;
    assign gsel     = gsel_raw;
    assign gsel_ctx = gsel_raw;
    wire g_any = cq_ok & (|elig_pre);

    // fields of the granted beat
    reg  [25:0] sel_ad;
    reg  [7:0]  sel_tag;
    always @(*) begin
        sel_ad = 26'd0; sel_tag = 8'd0;
        for (k = 0; k < 5; k = k + 1) begin
            if (gsel[k]) begin
                sel_ad  = cad_f[k*26 +: 26];
                sel_tag = ctag_f[k*8 +: 8];
            end
        end
    end
    wire       sel_wr   = |(gsel & cwr);
    wire [2:0] sel_cl   = {gsel[4], (gsel[2] | gsel[3]), (gsel[1] | gsel[3])};
    wire       sel_last = |(gsel & clast);

    // a best-effort grant continues the previous burst when it goes to the same
    // client whose request already had a beat granted (cst); evaluated inside if (be_g) where cq_ok=1
    wire cont_be = (gsel_pre[2] & cst[2] & be_eq[0]) |
                   (gsel_pre[3] & cst[3] & be_eq[1]) |
                   (gsel_pre[4] & cst[4] & be_eq[2]);
    (* syn_keep = 1 *) wire be_g_k = cq_ok & ~e01_blk & (elig_pre[2] | elig_pre[3] | elig_pre[4]);
    wire be_g    = be_g_k;
    // flags precomputed from registers: the counter value after one more beat / after a restart at 1
    wire starve_inc_hit = (STARVE == 8'd0) | (starve_cnt >= (STARVE - 8'd1));
    wire lock_inc_ok    = (({1'b0, lock_cnt} + 9'd1) < {1'b0, LOCK_MAX});
    wire lock_one_ok    = (9'd1 < {1'b0, LOCK_MAX});
    always @(posedge clk) begin
        if (!rst_n) begin
            be_last      <= 3'd4;
            pref3        <= 1'b0;
            lock_cnt     <= 8'd0;
            starve_cnt   <= 8'd0;
            starve_hit_q <= (STARVE == 8'd0);
            lock_ok_q    <= (8'd0 < LOCK_MAX);
        end else begin
            // starvation = cycles a pending CPU request has waited without being granted
            if (cv[4] & ~gsel[4]) begin
                if (starve_cnt != 8'hFF) starve_cnt <= starve_cnt + 8'd1;
                starve_hit_q <= starve_inc_hit;
            end else begin
                starve_cnt   <= 8'd0;
                starve_hit_q <= (STARVE == 8'd0);
            end
            if (be_g) begin
                be_last <= gsel[2] ? 3'd2 : gsel[3] ? 3'd3 : 3'd4;
                if (gsel[2]) pref3 <= 1'b1;
                if (gsel[3]) pref3 <= 1'b0;
                if (cont_be) begin
                    if (lock_cnt != 8'hFF) lock_cnt <= lock_cnt + 8'd1;
                    lock_ok_q <= lock_inc_ok;
                end else begin
                    lock_cnt  <= 8'd1;
                    lock_ok_q <= lock_one_ok;
                end
            end
        end
    end

    // ================================================================ G -> P register
    wire nx_gq_c1 = gsel[1] & cwr[1];
    wire nx_gq_c3 = gsel[3] & cwr[3];
    wire nx_gq_c4 = gsel[4] & cwr[4];
    always @(posedge clk) begin
        if (!rst_n) begin
            gq_v        <= 1'b0;
            gq_wr       <= 1'b0;
            gq_cl       <= 3'd0;
            gq_c1_q     <= 4'd0; gq_c3_q     <= 4'd0; gq_c4_q     <= 4'd0;
            gq_c1_mux_q <= 4'd0; gq_c3_mux_q <= 4'd0;
            gq_c1_av_q  <= 1'b0; gq_c3_av_q  <= 1'b0; gq_c4_av_q  <= 1'b0;
        end else begin
            gq_v        <= g_any;
            gq_wr       <= sel_wr;
            gq_cl       <= sel_cl;
            gq_c1_q     <= {4{nx_gq_c1}};
            gq_c3_q     <= {4{nx_gq_c3}};
            gq_c4_q     <= {4{nx_gq_c4}};
            gq_c1_mux_q <= {4{nx_gq_c1}};
            gq_c3_mux_q <= {4{nx_gq_c3}};
            gq_c1_av_q  <= nx_gq_c1;
            gq_c3_av_q  <= nx_gq_c3;
            gq_c4_av_q  <= nx_gq_c4;
        end
    end
    always @(posedge clk) begin
        gq_last <= sel_last;
        gq_ad   <= sel_ad;
        gq_tag  <= sel_tag;
    end
    assign grant = gq_v ? (5'b00001 << gq_cl) : 5'b00000;

    // ================================================================ P stage (4x72-bit mux fanout split)
    wire [287:0] p_wbeat;
    genvar pq;
    generate
        for (pq = 0; pq < 4; pq = pq + 1) begin : g_pwbeat
            assign p_wbeat[pq*72 +: 72] = gq_c1_mux_q[pq] ? wst_head1[pq*72 +: 72]
                                        : gq_c3_mux_q[pq] ? wst_head3[pq*72 +: 72]
                                                          : wst_head4[pq*72 +: 72];
        end
    endgenerate
    wire [11:0]  p_info  = {gq_tag, gq_last, gq_cl};

    eits_p10_ddr_dataq #(.PIPE_CAM(1), .BRAM_DATA(0), .REG_OUT(1)) u_dq (
        .clk(clk), .rst_n(rst_n),
        .push(p_wr), .push_data(p_wbeat[255:0]), .push_mask(p_wbeat[287:256]),
        .push_ad(gq_ad), .push_info(p_info),
        .pop(dq_pop), .head_data(dq_head_data), .head_mask(dq_head_mask),
        .head_ad(dq_head_ad), .head_info(dq_head_info), .head_seq(dq_head_seq), .count(dq_cnt),
        .cam_ad(gq_ad), .cam_hit(cam_hit), .cam_seq(cam_seq_w));

    // RAW dependency of a read: the youngest older write to the same beat that still waits for the IP data
    // channel.  `need` is its sequence number (data beats are numbered in push order); the read may be
    // presented once the IP has accepted more data beats than that number.
    reg cmd_v;
    reg [38:0] cmd_fields; // {tag,last,client,address,write}
    reg od_hit_q;
    reg [4:0] od_seq_q;
    always @(posedge clk) begin
        if (!rst_n) cmd_v <= 1'b0;
        else cmd_v <= gq_v;
        cmd_fields <= {gq_tag,gq_last,gq_cl,gq_ad,gq_wr};
        od_hit_q <= od_v && od_ad == gq_ad;
        od_seq_q <= od_seq;
    end
    wire need_v = cam_hit || od_hit_q;
    wire [4:0] need = cam_hit ? cam_seq_w : od_seq_q;
    /* verilator lint_off PINCONNECTEMPTY */
    wire cq_wr_ready;
    eits_p10_fifo #(.WIDTH(CQW), .AW(2), .DEPTH(4)) u_cq (
        .clk(clk), .rst_n(rst_n),
        .wr_valid(cmd_v), .wr_ready(cq_wr_ready),
        .wr_data({cmd_fields[38:27], need, (need_v && !cmd_fields[0]), cmd_fields[26:0]}),
        .rd_valid(cq_rd_valid), .rd_ready(cq_pop), .rd_data(cq_rd_data),
        .level(cq_level), .empty(/* open */), .full(/* open */));

    // 1-entry FF head register in front of u_rq_raw (BSRAM) so rq_rd_valid/rq_rd_data
    // launch from local flops (0.34 ns) instead of BSRAM DO (1.81 ns + 2.26 ns exit route).
    wire             rq_raw_wr_ready, rq_raw_rd_valid, rq_raw_empty;
    wire [11:0]      rq_raw_rd_data;
    wire [RQ_AW:0]   rq_raw_level;
    reg              rq_head_v;
    reg  [11:0]      rq_head_d;
    wire             rq_head_take = rq_head_v & mi_rd_data_valid;
    wire             rq_bypass    = p_rd & rq_raw_empty & (~rq_head_v | rq_head_take);
    wire             rq_raw_wr    = p_rd & ~rq_bypass;
    wire             rq_raw_rd    = rq_raw_rd_valid & (~rq_head_v | rq_head_take);
    wire             rq_wr_ready  = rq_bypass | rq_raw_wr_ready;

    eits_p10_fifo #(.WIDTH(12), .AW(RQ_AW), .DEPTH(RQ_DW[RQ_AW:0])) u_rq (
        .clk(clk), .rst_n(rst_n),
        .wr_valid(rq_raw_wr), .wr_ready(rq_raw_wr_ready), .wr_data(p_info),
        .rd_valid(rq_raw_rd_valid), .rd_ready(rq_raw_rd), .rd_data(rq_raw_rd_data),
        .level(rq_raw_level), .empty(rq_raw_empty), .full(/* open */));

    always @(posedge clk) begin
        if (!rst_n) begin
            rq_head_v <= 1'b0;
        end else if (rq_bypass) begin
            rq_head_v <= 1'b1;
        end else if (rq_raw_rd) begin
            rq_head_v <= 1'b1;
        end else if (rq_head_take) begin
            rq_head_v <= 1'b0;
        end
    end
    always @(posedge clk) begin
        if (rq_bypass)      rq_head_d <= p_info;
        else if (rq_raw_rd) rq_head_d <= rq_raw_rd_data;
    end
    assign rq_rd_valid = rq_head_v;
    assign rq_rd_data  = rq_head_d;
    assign rq_level    = rq_raw_level + {{RQ_AW{1'b0}}, rq_head_v};

    /* verilator lint_on PINCONNECTEMPTY */

    // ================================================================ IP command output stage
    wire        oc_acc    = oc_v & mi_cmd_ready;
    wire        h_need_v  = cq_rd_data[27];
    wire [4:0]  h_need    = cq_rd_data[32:28];
    /* verilator lint_off UNUSEDSIGNAL */
    wire [4:0]  h_diff    = h_need - dacc_cnt;                // only the sign is used: >= 0 = that data beat is not accepted yet
    /* verilator lint_on UNUSEDSIGNAL */
    wire        raw_hold  = h_need_v & ~h_diff[4];
    wire        promote_c = cq_rd_valid & ~raw_hold & (~oc_v | oc_acc);
    assign cq_pop = promote_c;

    always @(posedge clk) begin
        if (!rst_n) begin
            oc_v  <= 1'b0;
            oc_wr <= 1'b0;
        end else begin
            if (promote_c) begin
                oc_v  <= 1'b1;
                oc_wr <= cq_rd_data[0];
            end else if (oc_acc) begin
                oc_v  <= 1'b0;
            end
        end
    end
    always @(posedge clk) begin
        if (promote_c) begin
            oc_ad   <= cq_rd_data[26:1];
            oc_info <= {cq_rd_data[44:37], cq_rd_data[36], cq_rd_data[35:33]};
        end
    end
    assign mi_cmd_en = oc_v;
    assign mi_cmd    = {2'b00, ~oc_wr};
    assign mi_addr   = oc_v ? {oc_ad, 3'b000} : 29'd0;
    assign mi_burst  = 1'b1;

    // ================================================================ IP write-data output stage
    wire od_acc    = od_v & mi_wr_data_rdy;
    wire promote_d = (dq_cnt != 3'd0) & (~od_v | od_acc);
    (* syn_keep = 1 *) wire promote_d_ctl = (dq_cnt[2] | dq_cnt[1] | dq_cnt[0]) & ~(od_v & ~mi_wr_data_rdy);
    (* syn_keep = 1 *) wire promote_d_pop = promote_d;
    assign dq_pop  = promote_d_pop;
    always @(posedge clk) begin
        if (!rst_n) begin
            od_v      <= 1'b0;
            od_seq    <= 5'd0;
            dacc_cnt  <= 5'd0;
        end else begin
            if (od_acc) dacc_cnt <= dacc_cnt + 5'd1;
            if (promote_d_ctl) begin
                od_v      <= 1'b1;
                od_seq    <= dq_head_seq;
            end else if (od_acc) begin
                od_v      <= 1'b0;
            end
        end
    end
    always @(posedge clk) begin
        if (promote_d_ctl) begin
            od_ad   <= dq_head_ad;
            od_info <= dq_head_info;
        end
    end
    // dq_head_data / dq_head_mask come directly from u_dq's registered output stage,
    // updated on the exact promote_d (dq_pop) edge that latches od_v/od_ad/od_info/od_seq.
    // Driven directly without od_v AND-gating (reclaims 288 LUTs and removes 1 LUT level on clk_x1).
    assign mi_wr_data      = dq_head_data;
    assign mi_wr_data_en   = od_v;
    assign mi_wr_data_end  = od_v;
    assign mi_wr_data_mask = dq_head_mask;

    // ================================================================ write completion
    // A write beat completes when both its command and its data were accepted.
    wire        cmd_w_acc = oc_acc & oc_wr;
    reg  [3:0]  wdiff;          // (#write commands accepted) - (#data beats accepted), two's complement
    reg         comp_v;
    reg  [11:0] comp_info;
    wire        wd_neg = wdiff[3];
    wire        wd_pos = ~wdiff[3] & (wdiff != 4'd0);
    always @(posedge clk) begin
        if (!rst_n) begin
            wdiff  <= 4'd0;
            comp_v <= 1'b0;
        end else begin
            comp_v <= 1'b0;
            case ({cmd_w_acc, od_acc})
                2'b10: begin
                    wdiff <= wdiff + 4'd1;
                    if (wd_neg) comp_v <= 1'b1;
                end
                2'b01: begin
                    wdiff <= wdiff - 4'd1;
                    if (wd_pos) comp_v <= 1'b1;
                end
                2'b11: begin
                    comp_v <= 1'b1;
                end
                default: begin
                end
            endcase
        end
    end
    always @(posedge clk) begin
        case ({cmd_w_acc, od_acc})
            2'b10:   if (wd_neg) comp_info <= oc_info;
            2'b01:   if (wd_pos) comp_info <= od_info;
            2'b11:   comp_info <= wd_pos ? od_info : oc_info;
            default: ;
        endcase
    end
    wire [2:0] comp_cl   = comp_info[2:0];
    wire       comp_last = comp_info[3];
    wire [7:0] comp_tag  = comp_info[11:4];

    // outstanding write beats per client (granted, not yet completed): busy and the client-4 fence
    wire       cd1 = comp_v & (comp_cl == 3'd1);
    wire       cd3 = comp_v & (comp_cl == 3'd3);
    wire       cd4 = comp_v & (comp_cl == 3'd4);
    always @(posedge clk) begin
        if (!rst_n) begin
            wcnt1 <= 5'd0; wcnt3 <= 5'd0; wcnt4 <= 5'd0; w4_zero_q <= 1'b1;
        end else begin
            if (gsel[1] & ~cd1)       wcnt1 <= wcnt1 + 5'd1;
            else if (~gsel[1] & cd1)  wcnt1 <= wcnt1 - 5'd1;
            if (gsel[3] & ~cd3)       wcnt3 <= wcnt3 + 5'd1;
            else if (~gsel[3] & cd3)  wcnt3 <= wcnt3 - 5'd1;
            if ((gsel[4] & cwr[4]) & ~cd4)       wcnt4 <= wcnt4 + 5'd1;
            else if (~(gsel[4] & cwr[4]) & cd4)  wcnt4 <= wcnt4 - 5'd1;
            case ({(gsel[4] & cwr[4]), cd4})
                2'b10:   w4_zero_q <= 1'b0;
                2'b01:   w4_zero_q <= (wcnt4 == 5'd1);
                default: w4_zero_q <= w4_zero_q;
            endcase
        end
    end

    // ================================================================ read responses
    // 1-cycle registered read-return pipeline: decouples DDR3 PHY phy_rddata_valid_dly from
    // u_rsp2 (15 BSRAM CEA), u_rsp4 (260 FF CE), and VFB Small.mem CEA (291 clk_x1 endpoints).
    wire        rsp_v    = mi_rd_data_valid & rq_rd_valid;
    wire [2:0]  rsp_cl   = rq_rd_data[2:0];
    wire        rsp_last = rq_rd_data[3];
    wire [7:0]  rsp_tg   = rq_rd_data[11:4];

    (* syn_preserve = 1 *) reg rd_c0_v_q;
    (* syn_preserve = 1 *) reg rd_c2_v_q;
    (* syn_preserve = 1 *) reg rd_c4_v_q;
    reg         rd_last_q;
    reg  [7:0]  rd_tg_q;
    reg  [255:0] rd_d_q;
    always @(posedge clk) begin
        if (!rst_n) begin
            rd_c0_v_q <= 1'b0;
            rd_c2_v_q <= 1'b0;
            rd_c4_v_q <= 1'b0;
        end else begin
            rd_c0_v_q <= rsp_v & (rsp_cl == 3'd0);
            rd_c2_v_q <= rsp_v & (rsp_cl == 3'd2);
            rd_c4_v_q <= rsp_v & (rsp_cl == 3'd4);
        end
        if (rsp_v) begin
            rd_last_q <= rsp_last;
            rd_tg_q   <= rsp_tg;
            rd_d_q    <= mi_rd_data;
        end
    end

    wire         r2_push = rd_c2_v_q;
    wire         r4_push = rd_c4_v_q;
    /* verilator lint_off PINCONNECTEMPTY */
    wire         r2_wr_ready, r4_wr_ready;
    wire         r2_valid, r4_valid;
    wire [264:0] r2_data, r4_data;
    wire [RSP2_AW:0] r2_level;
    wire [RSP4_AW:0] r4_level;

    eits_p10_fifo #(.WIDTH(265), .AW(RSP2_AW), .DEPTH(RSP2_DW[RSP2_AW:0]), .STYLE(1)) u_rsp2 (
        .clk(clk), .rst_n(rst_n),
        .wr_valid(r2_push), .wr_ready(r2_wr_ready), .wr_data({rd_tg_q, rd_last_q, rd_d_q}),
        .rd_valid(r2_valid), .rd_ready(rdata_ready[2]), .rd_data(r2_data),
        .level(r2_level), .empty(/* open */), .full(/* open */));
    generate
        if (RSP4_DEPTH == 1) begin : g_rsp4_one
            reg         r4_v_q;
            reg [264:0] r4_d_q;
            assign r4_wr_ready = ~r4_v_q;
            assign r4_valid    = r4_v_q;
            assign r4_data     = r4_d_q;
            assign r4_level    = {{RSP4_AW{1'b0}}, r4_v_q};
            always @(posedge clk) begin
                if (!rst_n) begin
                    r4_v_q <= 1'b0;
                end else if (r4_push && ~r4_v_q) begin
                    r4_v_q <= 1'b1;
                end else if (r4_v_q && rdata_ready[4]) begin
                    r4_v_q <= 1'b0;
                end
            end
            always @(posedge clk) begin
                if (r4_push && ~r4_v_q)
                    r4_d_q <= {rd_tg_q, rd_last_q, rd_d_q};
            end
        end else begin : g_rsp4_fifo
            eits_p10_fifo #(.WIDTH(265), .AW(RSP4_AW), .DEPTH(RSP4_DW[RSP4_AW:0])) u_rsp4 (
                .clk(clk), .rst_n(rst_n),
                .wr_valid(r4_push), .wr_ready(r4_wr_ready), .wr_data({rd_tg_q, rd_last_q, rd_d_q}),
                .rd_valid(r4_valid), .rd_ready(rdata_ready[4]), .rd_data(r4_data),
                .level(r4_level), .empty(/* open */), .full(/* open */));
        end
    endgenerate

    /* verilator lint_on PINCONNECTEMPTY */

    wire r0_v   = rd_c0_v_q;
    wire r2_pop = r2_valid & rdata_ready[2];
    wire r4_pop = r4_valid & rdata_ready[4];

    assign rdata_valid = {r4_valid, 1'b0, r2_valid, 1'b0, r0_v};
    assign rdata_last  = {r4_data[256], 1'b0, r2_data[256], 1'b0, rd_last_q};
    assign rdata_tag   = {r4_data[264:257], 8'd0, r2_data[264:257], 8'd0, rd_tg_q};
    assign rdata       = {r4_data[255:0], 256'd0, r2_data[255:0], 256'd0, rd_d_q};

    reg [2:0] cq_reserved;
    always @(posedge clk) begin
        if (!rst_n) cq_reserved <= 3'd0;
        else if (g_any != cq_pop) cq_reserved <= cq_pop ? cq_reserved-3'd1 : cq_reserved+3'd1;
    end

    // queue-room flags: level <= DEPTH-2 in the next cycle.  A grant needs room for the beat that is in the
    // P stage (not counted yet) plus the new one, so this is exact when the P stage is busy and conservative
    // by one entry when it is idle.  The next-state compare is a constant compare on the level register.
    always @(posedge clk) begin
        if (!rst_n) begin
            cq_ok_q    <= 1'b1;
            dq_ok_q    <= 1'b1;
            dq_ok_c3_q <= 1'b1;
            dq_ok_c4_q <= 1'b1;
            rq_ok_q    <= 1'b1;
        end else begin
            // Every G-stage grant already owns a command slot, even while its
            // write dependency is being encoded or its CQ entry is in flight.
            case ({g_any,cq_pop})
                2'b10: cq_ok_q <= cq_reserved < 3'd3;
                2'b01: cq_ok_q <= 1'b1;
                default: cq_ok_q <= cq_reserved < 3'd4;
            endcase
            case ({p_wr, dq_pop})                           // write data queue (4 entries)
                2'b10:   begin dq_ok_q <= (dq_cnt <= 3'd1); dq_ok_c3_q <= (dq_cnt <= 3'd1); dq_ok_c4_q <= (dq_cnt <= 3'd1); end
                2'b01:   begin dq_ok_q <= (dq_cnt <= 3'd3); dq_ok_c3_q <= (dq_cnt <= 3'd3); dq_ok_c4_q <= (dq_cnt <= 3'd3); end
                default: begin dq_ok_q <= (dq_cnt <= 3'd2); dq_ok_c3_q <= (dq_cnt <= 3'd2); dq_ok_c4_q <= (dq_cnt <= 3'd2); end
            endcase
            case ({p_rd, rsp_v})                            // route queue (outstanding reads)
                2'b10:   rq_ok_q <= ({1'b0, rq_level} <= (RQ_DW - 3));
                2'b01:   rq_ok_q <= ({1'b0, rq_level} <= (RQ_DW - 1));
                default: rq_ok_q <= ({1'b0, rq_level} <= (RQ_DW - 2));
            endcase
        end
    end

    // response credit counters (reserved at grant, released when the client takes the beat)
    wire g_rd0 = gsel[0];
    wire g_rd2 = gsel[2];
    wire g_rd4 = gsel[4] & ~cwr[4];
    wire full2_inc = (used2 == (RSP2_DW - 9'd1));          // one more reservation exhausts the response FIFO
    wire full4_inc = (used4 == (RSP4_DW - 9'd1));
    wire used4_one = (used4 == 9'd1);
    always @(posedge clk) begin
        if (!rst_n) begin
            used0 <= 9'd0; used2 <= 9'd0; used4 <= 9'd0;
            full2_q <= 1'b0; full4_q <= 1'b0; u4_zero_q <= 1'b1;
        end else begin
            if (g_rd0 & ~r0_v)         used0 <= used0 + 9'd1;
            else if (~g_rd0 & r0_v)    used0 <= used0 - 9'd1;
            if (g_rd2 & ~r2_pop)       used2 <= used2 + 9'd1;
            else if (~g_rd2 & r2_pop)  used2 <= used2 - 9'd1;
            if (g_rd4 & ~r4_pop)       used4 <= used4 + 9'd1;
            else if (~g_rd4 & r4_pop)  used4 <= used4 - 9'd1;
            case ({g_rd2, r2_pop})
                2'b10:   full2_q <= full2_inc;
                2'b01:   full2_q <= 1'b0;
                default: full2_q <= full2_q;
            endcase
            case ({g_rd4, r4_pop})
                2'b10:   full4_q <= full4_inc;
                2'b01:   full4_q <= 1'b0;
                default: full4_q <= full4_q;
            endcase
            case ({g_rd4, r4_pop})
                2'b10:   u4_zero_q <= 1'b0;
                2'b01:   u4_zero_q <= used4_one;
                default: u4_zero_q <= u4_zero_q;
            endcase
        end
    end

    // ================================================================ rsp_done / rsp_tag
    reg  [4:0]  rd_done_q;
    reg  [7:0]  rd_tag0, rd_tag2, rd_tag4;
    always @(posedge clk) begin
        if (!rst_n) begin
            rd_done_q <= 5'd0;
        end else begin
            rd_done_q <= 5'd0;
            if (r0_v & rd_last_q)      rd_done_q[0] <= 1'b1;
            if (r2_pop & r2_data[256]) rd_done_q[2] <= 1'b1;
            if (r4_pop & r4_data[256]) rd_done_q[4] <= 1'b1;
        end
    end
    always @(posedge clk) begin
        if (r0_v & rd_last_q)      rd_tag0 <= rd_tg_q;
        if (r2_pop & r2_data[256]) rd_tag2 <= r2_data[264:257];
        if (r4_pop & r4_data[256]) rd_tag4 <= r4_data[264:257];
    end
    wire [4:0] wr_done_v;
    assign wr_done_v[0] = 1'b0;
    assign wr_done_v[2] = 1'b0;
    assign wr_done_v[1] = comp_v & comp_last & (comp_cl == 3'd1);
    assign wr_done_v[3] = comp_v & comp_last & (comp_cl == 3'd3);
    assign wr_done_v[4] = comp_v & comp_last & (comp_cl == 3'd4);
    assign rsp_done = rd_done_q | wr_done_v;
    assign rsp_tag  = {rd_done_q[4] ? rd_tag4 : comp_tag,
                       comp_tag,
                       rd_done_q[2] ? rd_tag2 : comp_tag,
                       comp_tag,
                       rd_done_q[0] ? rd_tag0 : comp_tag};

    // ================================================================ status
    assign busy[0] = cv[0] | nv[0] | (used0 != 9'd0);
    assign busy[1] = cv[1] | nv[1] | (wcnt1 != 5'd0) | (wst_cnt1 != 2'd0);
    assign busy[2] = cv[2] | nv[2] | (used2 != 9'd0);
    assign busy[3] = cv[3] | nv[3] | (wcnt3 != 5'd0) | (wst_cnt3 != 2'd0);
    assign busy[4] = cv[4] | nv[4] | (used4 != 9'd0) | (wcnt4 != 5'd0) | (wst_cnt4 != 2'd0);

    wire [RQ_AW+1:0] rq_free  = RQ_DW - {1'b0, rq_level};
    wire [8:0]       rq_free9 = {{(7-RQ_AW){1'b0}}, rq_free};      // RQ_AW <= 6
    wire [8:0]       cr2      = RSP2_DW - used2;
    wire [8:0]       cr4      = RSP4_DW - used4;
    localparam [7:0] WST3_D8 = WST3_DEPTH;
    assign credits[0*8 +: 8] = rq_free9[8] ? 8'd255 : rq_free9[7:0];
    assign credits[1*8 +: 8] = 8'd2 - {6'd0, wst_cnt1};
    assign credits[2*8 +: 8] = cr2[8] ? 8'd255 : cr2[7:0];
    assign credits[3*8 +: 8] = WST3_D8 - {6'd0, wst_cnt3};
    assign credits[4*8 +: 8] = cr4[8] ? 8'd255 : cr4[7:0];

    reg [3:0] err_q;
    always @(posedge clk) begin
        if (!rst_n) begin
            err_q <= 4'd0;
        end else begin
            if (mi_rd_data_valid & ~rq_rd_valid)  err_q[0] <= 1'b1;
            if ((r2_push & ~r2_wr_ready) | (r4_push & ~r4_wr_ready)) err_q[1] <= 1'b1;
            if (p_rd & ~rq_wr_ready)              err_q[2] <= 1'b1;
            if ((cmd_v & ~cq_wr_ready) | (p_wr & (dq_cnt == 3'd4))) err_q[3] <= 1'b1;
        end
    end
    assign err = err_q;

    /* verilator lint_off UNUSEDSIGNAL */
    wire unused_ok = &{1'b0, r2_level, r4_level};
    /* verilator lint_on UNUSEDSIGNAL */
endmodule
