// eits_p10_nonconv_exec - P12-07 generic non-conv executor behind the S1.7 nc_*
// hand-off; first slice P12-07a = MEAN36 (helmet node 58 "gap6": 96x6x6 -> 96x1x1).
//
// Contract: Phase 12 datapath contract S1.7 (hand-off), S2.2 (R3 read requester,
// W2 write requester of eits_p10_ddr_mux), S3 "Common" (fault/progress rules),
// S7.4 (MEAN36 minimal executor).  ADD, UP2X and MEAN2 are added later behind the
// same ports; until then every op/profile other than MEAN36 is refused (see below).
//
// Hand-off (node_exec -> executor): nc_start is a one-cycle pulse accepted only while
// idle; the fields that matter are sampled in that cycle (they need not stay stable).
// Back: nc_busy (high from the accepted start until the completion was popped, and
// forever after a fault), nc_done_valid/nc_done_ready (held until popped), nc_fault
// (sticky until dp reset) + nc_fault_code, nc_progress (registered, one pulse per unit
// of real work: read beat, processed beat, write beat, write ack, frontend sample,
// frontend result, accepted start, popped completion; no synthetic pulses).  No abort
// port: dp reset is the only recovery (S1.3).
//
// Fault codes (FAULT_INFO causes, S3 common):
//   0x02 shape/limit : op/profile not implemented in this slice, or geometry other than
//                      C=Cin=96, H=W=1, in_h=in_w=6, or src/dst base not 32 B aligned
//                      (raised in the cycle after nc_start, no DDR traffic is issued)
//   0x07 DMA         : rd_error with a beat, wr_err while writing (also one cycle after
//                      the last ack; a wr_err while no write can be in flight is ignored),
//                      or no DDR progress (no request
//                      accepted, no beat returned, no write accepted, no write ack) for
//                      DMA_TIMEOUT cycles while something is pending
//   0x09 numeric     : a negative S8 input byte (mean_vector error 5 semantics), a
//                      frontend/mean_vector fault or a lane error flag
//   0x0B internal    : rd_last at the wrong beat, beat without request (rd_ready is high
//                      from the start, so a beat before the first request is accepted or
//                      between two requests is caught), write ack with nothing
//                      outstanding, out-of-order/odd frontend result, nc_start while busy
//
// MEAN36 data path (nc_op 3 MEAN, nc_profile 5 MEAN36): per-channel serial sum.
//   The input is the CHW tensor 96 x 36 B = 3,456 B (108 beats) at nc_src_a_base, read
//   contiguously in 7 requests (six of 16 beats, one of 12; at most two outstanding).
//   Every 4-byte word of the tensor belongs to exactly one channel (36 B = 9 words),
//   so a 32 B beat is eight word sums that must be split at the channel boundary.  The
//   position of the beat start inside its channel (rin_q, in words) is known from the
//   beat order alone, so the split is decoded when the beat is taken (a 9-entry sequence
//   advanced per beat) and travels with the beat.  Three register stages:
//     S1 (at the beat handshake): the eight 10-bit word sums (byte adders), the
//        negative-byte flag and the split decode (complete flag + 8 word-in-running-channel
//        mask bits)
//     S2: the masked sums p (words that still belong to the running channel) and q (words
//        that start the next one), 13 bits each (two 8-input adder trees)
//     S3: acc + p (one adder): the words that finish the running channel complete its
//        13-bit sum, q starts the next one; completed channel sums are shifted into a
//        12-lane group register.
//   A complete group is handed to the emitter, which feeds the UNCHANGED
//   eits_p10_mean6x6_frontend / eits_mean_vector 36 samples per group (one 96-bit sample
//   per cycle through one register stage) whose lane l carries
//   v(i) = min(127, remaining sum of channel 12g+l) - a sum-preserving split of the
//   channel sum into 36 samples of 0..127, so the canonical module performs the
//   half-up quotient floor((sum + 18) / 36) bit-exactly (sum <= 36 x 127 always fits).
//   The 8 results (12 bytes each) are collected in a 96-byte buffer and written as three
//   32 B beats (byte enable all ones, 1-beat requests) to nc_dst_base; nc_done_valid is
//   raised after the three write acks.  No storage of the input tensor is needed
//   (S1/S2 + group register + emitter ~ 650 FF besides the 96-byte result buffer).
//   Cycle model: accumulation of group g+1 overlaps the emission of group g (38 cycles
//   per group, the frontend limit; the beat intake runs at one beat per two cycles), so
//   a node is about L_first + 29 + 8 x 38 + write.  Measured nc_start -> nc_done_valid
//   (tb_eits_p10_nonconv_exec): 344 cycles with an ideal memory (0-cycle read latency,
//   1-cycle write ack), 365..369 with read latency 12..16 and write ack 12 (contract
//   estimate S7.4: 404 including a 100-cycle allowance).
//   Timing (50 MHz, D1; planning proxy, not GowinSynthesis): in the carry-chain model of
//   tools/nonconv_exec_depth.py the longest single-cycle paths of the block are 7.1
//   LUT-equivalent units - the S2 adder tree and the canonical frontend's combinational
//   packet check feeding the fault collection; the former single-stage channel split
//   (r decode, 16 word masks, 7-adder tree, + acc, mux in one cycle) was 10.8.
//
// Parameters: DMA_TIMEOUT (< 1 behaves as 1) and MAX_WR_OUT (the executor issues exactly
//   three one-beat writes: any value >= 3 never throttles, a value < 1 is raised to 1 so
//   that the write phase can never deadlock on a degenerate setting).
//
// Reset: dp_rst_n clears control state only; data registers are never reset (the running
// accumulator state is re-initialised by every accepted start).  Synthesizable: no
// latches, no delays, hierarchical references only in testbenches.
module eits_p10_nonconv_exec #(
    parameter integer DMA_TIMEOUT = 1024,   // S1.4: no-progress limit before fault 0x07
    parameter integer MAX_WR_OUT  = 16      // maximum outstanding write requests (effective 1..3)
) (
    input  wire         clk,
    input  wire         rst_n,

    // ------------------------------------------------ node_exec hand-off (S1.7)
    input  wire         nc_start,
    input  wire [7:0]   nc_node,
    input  wire [3:0]   nc_op,
    input  wire [3:0]   nc_profile,
    input  wire [7:0]   nc_c,
    input  wire [9:0]   nc_h,
    input  wire [9:0]   nc_w,
    input  wire [7:0]   nc_cin,
    input  wire [9:0]   nc_in_h,
    input  wire [9:0]   nc_in_w,
    input  wire [31:0]  nc_src_a_base,
    input  wire [31:0]  nc_dst_base,
    input  wire [7:0]   nc_flags,
    input  wire [31:0]  nc_src_b_base,
    input  wire [31:0]  nc_param_w0,
    input  wire [31:0]  nc_param_w1,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [31:0]  nc_param_w2,
    input  wire [31:0]  nc_param_w3,
    input  wire [1:0]   nc_model,
    input  wire [15:0]  nc_frame_id,
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [839:0] nc_frame_cfg,
    output wire         nc_busy,
    output wire         nc_done_valid,
    input  wire         nc_done_ready,
    output wire         nc_fault,
    output wire [7:0]   nc_fault_code,
    output wire         nc_progress,

    // ------------------------------------------------ DDR read requester R3 (S2.2)
    output wire         rq_valid,
    input  wire         rq_ready,
    output wire [31:0]  rq_addr,
    output wire [7:0]   rq_beats,
    input  wire         rd_valid,
    output wire         rd_ready,
    input  wire [255:0] rd_data,
    input  wire         rd_last,
    input  wire         rd_error,

    // ------------------------------------------------ DDR write requester W2 (S2.2)
    output wire         wq_valid,
    input  wire         wq_ready,
    output wire [31:0]  wq_addr,
    output wire [255:0] wq_data,
    output wire [31:0]  wq_mask,
    output wire         wq_last,
    input  wire         wr_done,
    input  wire         wr_err,

    // ------------------------------------------------ Shared Numeric Domain (ADD -> u_nd)
    output wire         nd_owner_cmd_valid,
    input  wire         nd_owner_cmd_ready,
    output wire [1:0]   nd_owner_cmd_op,
    output wire [1:0]   nd_owner_cmd_producer,
    output wire [63:0]  nd_owner_cmd_numeric_lease,
    output wire [63:0]  nd_owner_cmd_job,
    output wire [31:0]  nd_owner_cmd_tag,
    output wire         nd_owner_cmd_registry_valid,
    output wire         nd_owner_cmd_quiescent,
    output wire [511:0] nd_owner_cmd_reference_bundle,
    output wire [6:0]   nd_owner_cmd_reference_available,
    output wire         nd_owner_cmd_reference_valid,
    output wire         add_join_drained,
    output wire         nd_ctx_valid,
    input  wire         nd_ctx_ready,
    output wire [1:0]   nd_ctx_producer,
    output wire [31:0]  nd_ctx_context_tag,
    output wire [31:0]  nd_ctx_destination_lease_tag,
    output wire [7:0]   nd_ctx_channels,
    output wire [15:0]  nd_ctx_plane_elements,
    input  wire [2:0]   nd_rq_credits_used,
    input  wire         nd_rq_fault,
    input  wire         nd_rq_coh_fault,
    output wire         add_rq_req_valid,
    input  wire         add_rq_req_ready,
    output wire [1:0]   add_rq_req_kind,
    output wire [31:0]  add_rq_req_transaction_tag,
    output wire [31:0]  add_rq_req_source_tag,
    output wire [11:0]  add_rq_req_lane_mask,
    output wire [15:0]  add_rq_req_pixel_index,
    output wire [7:0]   add_rq_req_channel_base,
    output wire [383:0] add_rq_req_acc,
    output wire [287:0] add_rq_req_multiplier,
    output wire [71:0]  add_rq_req_shift,
    output wire [11:0]  add_rq_req_relu,
    output wire [11:0]  add_rq_req_source_error,
    input  wire         add_rq_rsp_valid,
    output wire         add_rq_rsp_ready,
    input  wire [189:0] add_rq_rsp_metadata,
    input  wire [383:0] add_rq_rsp_payload,
    input  wire [11:0]  add_rq_rsp_error
);
    localparam [3:0] OP_MEAN     = 4'd3;
    localparam [3:0] PROF_MEAN36 = 4'd5;
    localparam [7:0] FC_SHAPE    = 8'h02;
    localparam [7:0] FC_DMA      = 8'h07;
    localparam [7:0] FC_NUM      = 8'h09;
    localparam [7:0] FC_INT      = 8'h0B;
    localparam [2:0] ST_IDLE = 3'd0, ST_RUN = 3'd1, ST_WRITE = 3'd2,
                     ST_DONE = 3'd3, ST_FAULT = 3'd4;
    localparam integer NGRP    = 8;         // 8 groups of 12 channels
    // parameter hardening: every setting elaborates to a working block (no silent deadlock)
    localparam integer  TMO_I      = (DMA_TIMEOUT < 1) ? 1 : DMA_TIMEOUT;
    localparam integer  TW         = $clog2(TMO_I + 1);
    localparam [31:0]   TMO_LAST32 = TMO_I - 1;
    localparam [TW-1:0] TMO_LAST   = TMO_LAST32[TW-1:0];
    localparam integer  WRL_I      = (MAX_WR_OUT < 1) ? 1 : ((MAX_WR_OUT > 3) ? 3 : MAX_WR_OUT);
    localparam [31:0]   WRL32      = WRL_I;
    localparam [1:0]    WR_LIM     = WRL32[1:0];    // three writes in total: outstanding count is 0..3

    // ------------------------------------------------------------ state
    reg [2:0]    st_q;
    reg          fault_q;
    reg [7:0]    fcode_q;
    reg          rq_valid_q;
    reg          rd_ready_q;
    reg          s1_valid_q;
    reg          v2_q;                       // stage S2 holds a beat
    reg          build_full_q;
    reg          em_busy_q;
    reg          smp_valid_q;
    reg          fe_start_q;
    reg          prog_q;
    reg [2:0]    rq_cnt_q;                   // read requests accepted
    reg [2:0]    rcv_cnt_q;                  // read requests completely received
    reg [3:0]    rb_cnt_q;                   // beats taken of the request in flight
    reg [3:0]    rin_q;                      // words of the running channel before the next beat to be taken
    reg [3:0]    lane_q;                     // channel sums collected in the group register
    reg [5:0]    em_s_q;                     // next sample of the group in emission
    reg [3:0]    em_grp_q;                   // groups handed to the frontend
    reg [3:0]    out_cnt_q;                  // frontend results captured
    reg [1:0]    wr_idx_q;                   // output beats issued
    reg [1:0]    wr_out_q;                   // write requests outstanding (at most three exist)
    reg [TW-1:0] tmo_q;
    // data registers (never reset)
    reg [26:0]   rq_addr_q;                  // next read request address >> 5
    reg [26:0]   dst_q;
    reg [7:0]    node_q;
    reg [79:0]   s1_w_q;                     // eight 10-bit word sums of the beat in S1
    reg          s1_neg_q;                   // some byte of that beat has bit 7 set
    reg          s1_cpl_q;                   // that beat completes the running channel
    reg [7:0]    s1_lo_q;                    // word j of that beat belongs to the running channel
    reg [12:0]   p2_q;                       // S2: sum of the words that belong to the running channel
    reg [12:0]   q2_q;                       // S2: sum of the words that start the next channel
    reg          c2_q;                       // S2: the beat completes the running channel
    reg [12:0]   acc_q;                      // running channel sum
    reg [155:0]  build_q;                    // 12 x 13-bit channel sums of the group being built
    reg [155:0]  rem_q;                      // 12 x 13-bit remaining sums of the group in emission
    reg [95:0]   smp_q;
    reg [2:0]    smp_grp_q;

    wire [767:0] ob_flat;                    // 8 group results, group g at [96g +: 96]

    // ------------------------------------------------------------ strobes
    wire idle_st = (st_q == ST_IDLE);
    wire run_st  = (st_q == ST_RUN);
    wire wr_st   = (st_q == ST_WRITE);
    wire done_st = (st_q == ST_DONE);
    wire ev_act  = run_st | wr_st;

    // start decode (combinational on the live hand-off, sampled in the start cycle)
    wire op_ok    = (nc_op == OP_MEAN) && (nc_profile == PROF_MEAN36);
    wire is_ext_op = ((nc_op == 4'd1) && (nc_profile == 4'd4)) ||
                     ((nc_op == 4'd4) && (nc_profile == 4'd7)) ||
                     ((nc_op == 4'd3) && (nc_profile == 4'd6));
    wire ext_busy, ext_done_valid, ext_fault, ext_progress;
    wire [7:0] ext_fault_code;
    wire ext_rq_valid, ext_rd_ready, ext_wq_valid, ext_wq_last;
    wire [31:0] ext_rq_addr, ext_wq_addr, ext_wq_mask;
    wire [7:0] ext_rq_beats;
    wire [255:0] ext_wq_data;

    wire geom_ok  = (nc_c == 8'd96) && (nc_cin == 8'd96) && (nc_h == 10'd1) &&
                    (nc_w == 10'd1) && (nc_in_h == 10'd6) && (nc_in_w == 10'd6);
    wire align_ok = (nc_src_a_base[4:0] == 5'd0) && (nc_dst_base[4:0] == 5'd0);
    wire start_acc    = nc_start && idle_st && !ext_busy && !is_ext_op;
    wire start_good   = start_acc && op_ok && geom_ok && align_ok;
    wire start_reject = start_acc && !(op_ok && geom_ok && align_ok);
    wire start_bad    = nc_start && (run_st | wr_st | done_st);
    wire ext_start_go  = nc_start && idle_st && !ext_busy && is_ext_op;
    wire ext_start_bad = nc_start && ext_busy && !ext_fault;

    wire        fe_in_ready, fe_out_valid, fe_busy, fe_done, fe_fault;
    wire [95:0] fe_out_data;
    wire [2:0]  fe_out_group;
    wire [11:0] fe_out_mask, fe_out_error;
    wire [31:0] fe_out_tag;

    // ---- read side
    wire rq_acc    = rq_valid_q && rq_ready;
    wire rd_take   = rd_valid && rd_ready_q;
    wire exp_last  = (rb_cnt_q == ((rcv_cnt_q == 3'd6) ? 4'd11 : 4'd15));
    wire rd_wait   = (rq_cnt_q != rcv_cnt_q);
    wire want_req  = run_st && !rq_valid_q && (rq_cnt_q < 3'd7) &&
                     ((rq_cnt_q - rcv_cnt_q) < 3'd2);

    // ---- S1: word sums of the beat on rd_data (registered at rd_take) and the channel-split
    // decode of that beat.  rin_q = position (in words) of the first word of the beat inside its
    // channel: 0 = a new channel starts with the beat, else the running channel still needs 9-rin
    // words.  The sequence 0,8,7,..,1,0,8,.. advances once per beat taken.
    wire [79:0] w_nxt;
    wire [7:0]  lo_nxt;                      // word j belongs to the running channel
    wire        cpl_nxt = (rin_q != 4'd0);
    wire [3:0]  nlo_nxt = (rin_q == 4'd0) ? 4'd8 : (4'd9 - rin_q);
    genvar k, j, l;
    generate
        for (j = 0; j < 8; j = j + 1) begin : g_ws
            localparam [3:0] JJ = j;
            assign w_nxt[10*j +: 10] = {2'b00, rd_data[32*j +: 8]} + {2'b00, rd_data[32*j+8 +: 8]} +
                                       {2'b00, rd_data[32*j+16 +: 8]} + {2'b00, rd_data[32*j+24 +: 8]};
            assign lo_nxt[j] = (nlo_nxt > JJ);
        end
    endgenerate
    wire neg_nxt = |{rd_data[255], rd_data[247], rd_data[239], rd_data[231], rd_data[223], rd_data[215],
                     rd_data[207], rd_data[199], rd_data[191], rd_data[183], rd_data[175], rd_data[167],
                     rd_data[159], rd_data[151], rd_data[143], rd_data[135], rd_data[127], rd_data[119],
                     rd_data[111], rd_data[103], rd_data[95],  rd_data[87],  rd_data[79],  rd_data[71],
                     rd_data[63],  rd_data[55],  rd_data[47],  rd_data[39],  rd_data[31],  rd_data[23],
                     rd_data[15],  rd_data[7]};

    // ---- S2: masked sums (S1 -> p2/q2).  The beat advances when S2 is free or is being consumed.
    wire [79:0] w_lo, w_hi;                  // word sums below / from the boundary (others 0)
    generate
        for (j = 0; j < 8; j = j + 1) begin : g_sp
            assign w_lo[10*j +: 10] = s1_lo_q[j] ? s1_w_q[10*j +: 10] : 10'd0;
            assign w_hi[10*j +: 10] = s1_lo_q[j] ? 10'd0 : s1_w_q[10*j +: 10];
        end
    endgenerate
    wire [12:0] p_sum = (({3'd0, w_lo[9:0]}   + {3'd0, w_lo[19:10]}) + ({3'd0, w_lo[29:20]} + {3'd0, w_lo[39:30]})) +
                        (({3'd0, w_lo[49:40]} + {3'd0, w_lo[59:50]}) + ({3'd0, w_lo[69:60]} + {3'd0, w_lo[79:70]}));
    wire [12:0] q_sum = (({3'd0, w_hi[9:0]}   + {3'd0, w_hi[19:10]}) + ({3'd0, w_hi[29:20]} + {3'd0, w_hi[39:30]})) +
                        (({3'd0, w_hi[49:40]} + {3'd0, w_hi[59:50]}) + ({3'd0, w_hi[69:60]} + {3'd0, w_hi[79:70]}));

    // ---- S3: channel accumulation (S2 -> acc/group register).  A beat that completes a channel
    // waits while the group register still holds an unconsumed group.
    wire        s3_go  = v2_q && !(c2_q && build_full_q);
    wire        s2_go  = s1_valid_q && (!v2_q || s3_go);
    wire [12:0] s3_tot = acc_q + p2_q;

    // ---- emitter: lane l sample = min(127, remaining sum); remaining -= sample
    wire        xfer = build_full_q && !em_busy_q;
    wire        stage_free = !smp_valid_q || fe_in_ready;
    wire        push      = em_busy_q && stage_free;
    wire        push_last = push && (em_s_q == 6'd35);
    wire [95:0]  em_smp;
    wire [155:0] rem_nxt;
    generate
        for (l = 0; l < 12; l = l + 1) begin : g_em
            wire [12:0] rem = rem_q[13*l +: 13];
            wire        big = |rem[12:7];
            assign em_smp[8*l +: 8]   = {1'b0, big ? 7'd127 : rem[6:0]};
            assign rem_nxt[13*l +: 13] = big ? (rem - 13'd127) : 13'd0;
        end
    endgenerate

    wire fe_take  = smp_valid_q && fe_in_ready;
    wire out_take = run_st && fe_out_valid;         // out_ready is tied high

    // ---- write side
    wire wq_valid_w = wr_st && (wr_idx_q != 2'd3) && (wr_out_q < WR_LIM);
    wire wq_acc     = wq_valid_w && wq_ready;

    // ------------------------------------------------------------ faults
    wire [31:0] exp_tag = {16'h4E58, node_q, 5'd0, out_cnt_q[2:0]};
    wire pend    = rq_valid_q | (rd_wait & rd_ready_q) | wq_valid_w | (wr_out_q != 2'd0);
    wire prog_ev = rq_acc | rd_take | wq_acc | (wr_done & wr_st);
    wire tmo_hit = ev_act & pend & ~prog_ev & (tmo_q == TMO_LAST);
    wire ev_dma  = ev_act & ((rd_take & rd_error) | (wr_err & wr_st) | tmo_hit);
    wire ev_num  = ev_act & ((s1_valid_q & s1_neg_q) | fe_fault |
                             (out_take & (|fe_out_error)));
    wire ev_int  = ev_act & ((rd_take & (rd_last != exp_last)) |
                             (rd_take & !rd_wait) |
                             (wr_done & (wr_out_q == 2'd0) & !wq_acc) |
                             (out_take & ((fe_out_group != out_cnt_q[2:0]) |
                                          (fe_out_mask != 12'hFFF) |
                                          (fe_out_tag != exp_tag) |
                                          (out_cnt_q == 4'd8))) |
                             (fe_done & fe_busy));
    wire fault_set = !fault_q & (ev_dma | ev_num | ev_int | start_bad | start_reject);
    wire [7:0] fcode_nxt = ev_dma ? FC_DMA : ev_num ? FC_NUM :
                           (ev_int | start_bad) ? FC_INT : FC_SHAPE;

    // ------------------------------------------------------------ control
    wire       s1_valid_nx = rd_take | (s1_valid_q & ~s2_go);
    wire       v2_nx       = s2_go | (v2_q & ~s3_go);
    wire [2:0] rcv_nx      = rcv_cnt_q + {2'd0, rd_take & exp_last};

    always @(posedge clk) begin
        if (!rst_n) begin
            st_q <= ST_IDLE;   fault_q <= 1'b0;  fcode_q <= 8'd0;
            rq_valid_q <= 1'b0; rd_ready_q <= 1'b0; s1_valid_q <= 1'b0; v2_q <= 1'b0;
            build_full_q <= 1'b0; em_busy_q <= 1'b0; smp_valid_q <= 1'b0;
            fe_start_q <= 1'b0; prog_q <= 1'b0;
            rq_cnt_q <= 3'd0; rcv_cnt_q <= 3'd0; rb_cnt_q <= 4'd0; rin_q <= 4'd0;
            lane_q <= 4'd0; em_s_q <= 6'd0; em_grp_q <= 4'd0; out_cnt_q <= 4'd0;
            wr_idx_q <= 2'd0; wr_out_q <= 2'd0; tmo_q <= {TW{1'b0}};
        end else begin
            fe_start_q <= start_good;
            prog_q <= rq_acc | rd_take | s3_go | wq_acc | (wr_done & wr_st) | fe_take |
                      out_take | start_good | (done_st & nc_done_ready);
            if (fault_set) begin
                fault_q <= 1'b1;  fcode_q <= fcode_nxt;  st_q <= ST_FAULT;
                rq_valid_q <= 1'b0;  rd_ready_q <= 1'b0;  tmo_q <= {TW{1'b0}};
            end else begin
                if (!ev_act || !pend || prog_ev) tmo_q <= {TW{1'b0}};
                else                             tmo_q <= tmo_q + {{(TW-1){1'b0}}, 1'b1};
                case (st_q)
                    ST_IDLE: if (start_good) begin
                        st_q <= ST_RUN;
                        rq_valid_q <= 1'b1;  rd_ready_q <= 1'b1;
                        s1_valid_q <= 1'b0;  v2_q <= 1'b0;  build_full_q <= 1'b0;  em_busy_q <= 1'b0;
                        smp_valid_q <= 1'b0;
                        rq_cnt_q <= 3'd0;  rcv_cnt_q <= 3'd0;  rb_cnt_q <= 4'd0;
                        rin_q <= 4'd0;  lane_q <= 4'd0;  em_s_q <= 6'd0;  em_grp_q <= 4'd0;
                        out_cnt_q <= 4'd0;  wr_idx_q <= 2'd0;  wr_out_q <= 2'd0;
                    end
                    ST_RUN: begin
                        // read requests: 16 beats each, the seventh 12
                        if (rq_acc) begin
                            rq_valid_q <= 1'b0;
                            rq_cnt_q   <= rq_cnt_q + 3'd1;
                        end else if (want_req) begin
                            rq_valid_q <= 1'b1;
                        end
                        // beat intake into S1 (rd_ready is a register: next-state based)
                        if (rd_take) begin
                            rb_cnt_q <= exp_last ? 4'd0 : rb_cnt_q + 4'd1;
                            rcv_cnt_q <= rcv_nx;
                            rin_q <= (rin_q == 4'd0) ? 4'd8 : rin_q - 4'd1;
                        end
                        s1_valid_q <= s1_valid_nx;
                        v2_q <= v2_nx;
                        rd_ready_q <= !s1_valid_nx && (rcv_nx != 3'd7);
                        // S3: channel accumulation, group register
                        if (s3_go && c2_q) begin
                            if (lane_q == 4'd11) begin
                                lane_q <= 4'd0;
                                build_full_q <= 1'b1;
                            end else begin
                                lane_q <= lane_q + 4'd1;
                            end
                        end
                        // emitter
                        if (xfer) begin
                            build_full_q <= 1'b0;
                            em_busy_q <= 1'b1;
                            em_s_q <= 6'd0;
                        end
                        if (push) begin
                            smp_valid_q <= 1'b1;
                            em_s_q <= push_last ? 6'd0 : em_s_q + 6'd1;
                            if (push_last) begin
                                em_busy_q <= 1'b0;
                                em_grp_q <= em_grp_q + 4'd1;
                            end
                        end else if (fe_in_ready) begin
                            smp_valid_q <= 1'b0;
                        end
                        if (out_take) out_cnt_q <= out_cnt_q + 4'd1;
                        if (out_cnt_q == 4'd8 && fe_done) st_q <= ST_WRITE;
                    end
                    ST_WRITE: begin
                        if (wq_acc) wr_idx_q <= wr_idx_q + 2'd1;
                        wr_out_q <= wr_out_q + {1'b0, wq_acc} - {1'b0, wr_done};
                        if (wr_idx_q == 2'd3 && wr_out_q == 2'd0) st_q <= ST_DONE;
                    end
                    ST_DONE: if (nc_done_ready) st_q <= ST_IDLE;
                    default: ;
                endcase
            end
        end
    end

    // data registers
    always @(posedge clk) begin
        if (start_good) begin
            dst_q <= nc_dst_base[31:5];
            node_q <= nc_node;
            rq_addr_q <= nc_src_a_base[31:5];
            acc_q <= 13'd0;
        end else begin
            if (rq_acc) rq_addr_q <= rq_addr_q + 27'd16;
            if (s3_go) begin
                acc_q <= c2_q ? q2_q : s3_tot;
                if (c2_q) build_q <= {s3_tot, build_q[155:13]};
            end
        end
        if (rd_take) begin
            s1_w_q   <= w_nxt;
            s1_neg_q <= neg_nxt;
            s1_cpl_q <= cpl_nxt;
            s1_lo_q  <= lo_nxt;
        end
        if (s2_go) begin
            p2_q <= p_sum;
            q2_q <= q_sum;
            c2_q <= s1_cpl_q;
        end
        if (xfer) rem_q <= build_q;
        else if (push) rem_q <= rem_nxt;
        if (push) begin
            smp_q <= em_smp;
            smp_grp_q <= em_grp_q[2:0];
        end
    end

    // ------------------------------------------------------------ frontend
    eits_p10_mean6x6_frontend u_fe (
        .clk(clk), .rst_n(rst_n), .start(fe_start_q),
        .in_valid(smp_valid_q), .in_ready(fe_in_ready), .in_data(smp_q),
        .in_lane_mask(12'hFFF), .in_tag({16'h4E58, node_q, 5'd0, smp_grp_q}),
        .out_valid(fe_out_valid), .out_ready(1'b1), .out_data(fe_out_data),
        .out_group(fe_out_group), .out_mask(fe_out_mask), .out_error(fe_out_error),
        .out_tag(fe_out_tag), .busy(fe_busy), .done(fe_done), .fault(fe_fault)
    );

    // ------------------------------------------------------------ result buffer
    generate
        for (k = 0; k < NGRP; k = k + 1) begin : g_ob
            localparam [2:0] GG = k;
            reg [95:0] grp_q;
            always @(posedge clk) if (out_take && (fe_out_group == GG)) grp_q <= fe_out_data;
            assign ob_flat[96*k +: 96] = grp_q;
        end
    endgenerate

    // ------------------------------------------------------------ extension (ADD / UP2X / MEAN2)
    eits_p10_nonconv_ext #(
        .DMA_TIMEOUT(DMA_TIMEOUT),
        .MAX_WR_OUT(MAX_WR_OUT)
    ) u_ext (
        .clk(clk), .rst_n(rst_n),
        .ext_start(ext_start_go), .ext_start_bad(ext_start_bad),
        .nc_op(nc_op), .nc_profile(nc_profile), .nc_flags(nc_flags),
        .nc_c(nc_c), .nc_h(nc_h), .nc_w(nc_w),
        .nc_cin(nc_cin), .nc_in_h(nc_in_h), .nc_in_w(nc_in_w),
        .nc_src_a_base(nc_src_a_base), .nc_src_b_base(nc_src_b_base), .nc_dst_base(nc_dst_base),
        .nc_param_w0(nc_param_w0), .nc_param_w1(nc_param_w1), .nc_frame_cfg(nc_frame_cfg),
        .ext_busy(ext_busy), .ext_done_valid(ext_done_valid), .ext_done_ready(nc_done_ready),
        .ext_fault(ext_fault), .ext_fault_code(ext_fault_code), .ext_progress(ext_progress),
        .rq_valid(ext_rq_valid), .rq_ready(rq_ready), .rq_addr(ext_rq_addr), .rq_beats(ext_rq_beats),
        .rd_valid(rd_valid), .rd_ready(ext_rd_ready), .rd_data(rd_data),
        .rd_last(rd_last), .rd_error(rd_error),
        .wq_valid(ext_wq_valid), .wq_ready(wq_ready), .wq_addr(ext_wq_addr), .wq_data(ext_wq_data),
        .wq_mask(ext_wq_mask), .wq_last(ext_wq_last), .wr_done(wr_done), .wr_err(wr_err),
        .nd_owner_cmd_valid(nd_owner_cmd_valid), .nd_owner_cmd_ready(nd_owner_cmd_ready),
        .nd_owner_cmd_op(nd_owner_cmd_op), .nd_owner_cmd_producer(nd_owner_cmd_producer),
        .nd_owner_cmd_numeric_lease(nd_owner_cmd_numeric_lease), .nd_owner_cmd_job(nd_owner_cmd_job),
        .nd_owner_cmd_tag(nd_owner_cmd_tag), .nd_owner_cmd_registry_valid(nd_owner_cmd_registry_valid),
        .nd_owner_cmd_quiescent(nd_owner_cmd_quiescent), .nd_owner_cmd_reference_bundle(nd_owner_cmd_reference_bundle),
        .nd_owner_cmd_reference_available(nd_owner_cmd_reference_available), .nd_owner_cmd_reference_valid(nd_owner_cmd_reference_valid),
        .add_join_drained(add_join_drained),
        .nd_ctx_valid(nd_ctx_valid), .nd_ctx_ready(nd_ctx_ready), .nd_ctx_producer(nd_ctx_producer),
        .nd_ctx_context_tag(nd_ctx_context_tag), .nd_ctx_destination_lease_tag(nd_ctx_destination_lease_tag),
        .nd_ctx_channels(nd_ctx_channels), .nd_ctx_plane_elements(nd_ctx_plane_elements),
        .nd_rq_credits_used(nd_rq_credits_used), .nd_rq_fault(nd_rq_fault), .nd_rq_coh_fault(nd_rq_coh_fault),
        .add_rq_req_valid(add_rq_req_valid), .add_rq_req_ready(add_rq_req_ready),
        .add_rq_req_kind(add_rq_req_kind), .add_rq_req_transaction_tag(add_rq_req_transaction_tag),
        .add_rq_req_source_tag(add_rq_req_source_tag), .add_rq_req_lane_mask(add_rq_req_lane_mask),
        .add_rq_req_pixel_index(add_rq_req_pixel_index), .add_rq_req_channel_base(add_rq_req_channel_base),
        .add_rq_req_acc(add_rq_req_acc), .add_rq_req_multiplier(add_rq_req_multiplier),
        .add_rq_req_shift(add_rq_req_shift), .add_rq_req_relu(add_rq_req_relu),
        .add_rq_req_source_error(add_rq_req_source_error),
        .add_rq_rsp_valid(add_rq_rsp_valid), .add_rq_rsp_ready(add_rq_rsp_ready),
        .add_rq_rsp_metadata(add_rq_rsp_metadata), .add_rq_rsp_payload(add_rq_rsp_payload),
        .add_rq_rsp_error(add_rq_rsp_error)
    );

    // ------------------------------------------------------------ outputs
    wire [31:0] m36_wq_mask = 32'hFFFF_FFFF;
    assign nc_busy       = (!idle_st) | ext_busy;
    assign nc_done_valid = done_st | ext_done_valid;
    assign nc_fault      = fault_q | ext_fault;
    assign nc_fault_code = fault_q ? fcode_q : ext_fault_code;
    assign nc_progress   = prog_q | ext_progress;
    assign rq_valid  = rq_valid_q | ext_rq_valid;
    assign rq_addr   = ext_busy ? ext_rq_addr  : {rq_addr_q, 5'b00000};
    assign rq_beats  = ext_busy ? ext_rq_beats : ((rq_cnt_q == 3'd6) ? 8'd12 : 8'd16);
    assign rd_ready  = rd_ready_q | ext_rd_ready;
    assign wq_valid  = wq_valid_w | ext_wq_valid;
    assign wq_addr   = ext_busy ? ext_wq_addr  : {dst_q + {25'd0, wr_idx_q}, 5'b00000};
    assign wq_data   = ext_busy ? ext_wq_data  :
                       ((wr_idx_q == 2'd0) ? ob_flat[255:0] :
                        (wr_idx_q == 2'd1) ? ob_flat[511:256] : ob_flat[767:512]);
    assign wq_mask   = ext_busy ? ext_wq_mask  : m36_wq_mask;
    assign wq_last   = ext_busy ? ext_wq_last  : 1'b1;
endmodule
