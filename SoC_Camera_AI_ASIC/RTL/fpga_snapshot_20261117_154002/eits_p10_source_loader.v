// eits_p10_source_loader - Phase 12 source loader (RTL Plan P12-04, Verification
// Plan VM-15, contract S3.2).  Writes the patch of ONE tile (DENSE / STEM / OCR)
// or of ONE (tile, group) (DW) from the CHW int8 tensor in DDR into one pool of
// the canonical eits_source_hub, in the exact word placement of Spec D.12 /
// Table icd:pool, including the zero padding, and owns the pool flag registers
// and the generation protocol of the hub.
//
// ---------------------------------------------------------------- job channel
//   sl_req_valid/ready   job request, payload held stable until ready.  The
//                        loader accepts a job while its request generator is idle
//                        (so job k+1 is accepted while job k still streams into
//                        its pool: depth 2, completions in order).
//   sl_layout   0 DENSE_S8  1 DENSE_S1  2 DW  3 STEM_RGB  4 STEM_GRAY  5 OCR16
//               6 OCR8 (7 reserved -> fault 0x02)
//   sl_pool     target pool, sl_gen the pool generation (never 0, unique per load)
//   sl_src_base DDR byte address of the source tensor; element (c,y,x) is at
//               base + c*in_h*in_w + y*in_w + x (layout 1: the spike image of
//               node 9, byte c*(in_h*in_w/8) + y*(in_w/8) + x/8, bit x%8)
//   sl_cbase/sl_nchan  first channel and channel count (DW: the 12 channels of
//               one group; all other layouts load channels 0..nchan-1)
//   sl_hp/sl_wp patch rows/columns (hp<=24, wp<=2*MAXW = 40), sl_oy/sl_ox signed origin
//               of the patch in the source plane (rows/columns outside the plane
//               are written as zero words)
//   sl_done_valid/ready  pool committed (loaded=1); one done per accepted job,
//               in order (held until popped)
//   sl_pool_free_pulse[p]  one-cycle pulse: compute has finished with pool p
//               (node_exec pulses 2'b11 at node start).  A job for a pool that
//               is not free WAITS inside the loader and starts in the cycle after
//               the pulse (flags change in that cycle, the first DDR request
//               follows two cycles later).
//   sl_init_done  the reset sweep has finished; sl_busy  a job is in flight.
//
// ---------------------------------------------------------------- hub side
//   pool_mode_known / pool_mode_load / pool_lease_active / pool_loaded /
//   pool_generation are REGISTERS of this block (the same wires feed the hub and
//   the dynamic source_pool_status record, W4, bit order [135:72] gen1, [71:8]
//   gen0, [7:6] known, [5:4] loaded, [3:2] mode_load, [1:0] lease_active).
//   Protocol per job on pool p (Spec D.12 steps a-g):
//     (b) in ONE cycle: loaded[p]=0, mode_load[p]=1, generation[p]=sl_gen
//         (known/lease_active stay 1) -- when the pool is free;
//     (c) load beats: load_valid=1, load_pool=p, load_lease=generation[p],
//         load_a_ce confined to the 32 units of pool p, byte enable 2'b11 on
//         every CE'd unit, one word per unit and beat, a DIFFERENT row per unit
//         allowed, every word of the patch exactly once;
//     (d) load_valid and load_a_ce are dropped TOGETHER after the last beat;
//     (e) one cycle later: mode_load[p]=0, loaded[p]=1 and sl_done.
//   load_ready of the hub is a protocol check (hub packet_ok), not
//   backpressure: load_valid=1 with load_ready=0 is fault 0x09.  The hub load
//   port is driven by registers only (load_*).
//
// ---------------------------------------------------------------- DDR side (R2)
//   rq_valid/ready/addr/beats : one request per segment that has data, address
//   32 B aligned, 1..2 beats, issued in segment order.  rd_valid/ready/data/last/
//   error : the shared in-order return path; rd_ready is a REGISTER (a one-
//   entry skid absorbs the beat that was accepted while the funnel was blocked).
//   A segment (c,y) is the live part of one patch row: n = min(ox+wp,in_w) -
//   max(ox,0) bytes at A = base + c*in_h*in_w + y*in_w + max(ox,0); rows outside
//   [0,in_h) and jobs with n = 0 need no DDR read (zero rows).  Requests may
//   cross 4 KiB (no such rule on the engine masters, S2.1).
//
// ---------------------------------------------------------------- micro-architecture
//   1. request port: derived values (plane stride, first-row address) come from
//      a free-running pipeline on the payload, so a request that has been held
//      for 2 cycles is accepted without start-up bubble;
//   2. request generator (one segment per cycle, order of S3.2.1: DENSE/STEM/OCR
//      plane group -> row -> lane, DW row -> lane): writes a header and one
//      descriptor per segment into a 32-entry LUTRAM FIFO and the DDR request
//      into the request register; the DDR requests of a job are issued only
//      after its pool is free (no head-of-line hazard with weight/param fetches);
//   3. segment aligner ("funnel"): beat skid + 66-byte window {beat1, beat0, 2
//      spare bytes}, 7-stage byte barrel shifter (amount = beat select +
//      offset + 2 - left pad) and byte mask [left, left+n): produces the patch
//      row in pool word order with zero padding in ONE cycle after the last
//      beat; a segment with no data (zero row) places zeros;
//   4. lane-bound slots (SLOTS = 12, or 8: lane l uses slot l mod SLOTS): each
//      holds one row (20 words) and streams 1 word/cycle; a new row is loaded in
//      the cycle of the last word of the previous one;
//   5. per-unit AND-OR merge (each hub unit has at most two candidate lanes:
//      lane u/4 for the 4-aligned units of DENSE/STEM/OCR, lane u/2 for DW) and a
//      registered load bus; two lanes never drive one unit (checked -> 0x0B);
//   6. the rows of job k+1 are placed only after job k has committed (a load beat
//      carries ONE pool and ONE lease);
//   7. reset sweep (INIT_SWEEP=1): flags known=lease=1, mode_load=1, loaded=0,
//      generation=64'h1 for both pools, then 2 x 1024 zero beats (all 32 units,
//      byte enable 2'b11) -> mode_load=0, sl_init_done=1.
//
// Placement (Spec D.12, coordinates local to the patch, word = 16 bit, even x in
// the low byte): DENSE/OCR unit = 4*(c%8), row = (c>>3)*plane_words +
// py*words_row + px/2; STEM unit = 4*c, row = 17*py + px/2 (fixed 17-word row
// pitch); DENSE_S1: px/16 and bit px%16; DW unit = 2*(c-cbase) + (ys%2), row =
// (ys>>1)*words_row + xs/2.  A DENSE-like row index >= 1024 is fault 0x02 and is
// detected at accept, before the pool flags change.
//
// Faults (sticky until reset, first cause wins; events act one cycle later):
//   0x02 geometry outside the limits (hp>24, wp>2*MAXW, nchan limits, pad left > 2,
//        layout 7, S1 alignment, a row >= 1024 (checked at accept), a segment that
//        would need 3 beats), 0x07 DDR error / no beat for DMA_TIMEOUT cycles, 0x09 hub
//   load_ready low during a beat, 0x0B internal (two lanes on one unit,
//   unexpected/misplaced beat, same pool requested twice without a free pulse,
//   free pulse during a load, queue violations).
// progress: one pulse per unit of real work (DDR request, DDR beat, load beat,
// job accept/activate/commit).
//
// Notes on the contract (S3.2) and limits of this implementation:
//   * sl_req_ready needs a payload that has been presented for 4 cycles (registered derived-value
//     pipeline: plane stride, first-row address, geometry checks), it restarts after every accept;
//     with node_exec presenting job k+1 while job k is generated this is hidden.
//   * the DDR requests of a job are issued only after its pool is free (activation), never before:
//     a request stuck in the shared in-order return path behind a job that waits for a pool could
//     delay the weight/parameter fetches that the compute of that very pool depends on;
//   * flag activation needs only the free pool; the header descriptor is pushed in the same cycle
//     when the 32-entry FIFO has room, otherwise as soon as it has;
//   * DENSE_S1 (layout 1) supports patches with wp, ox and in_w multiples of 8 and ox >= 0 (spike
//     image rows are byte aligned; the real node 10 has tiles 16/16/8 of in_w = 40), else 0x02;
//   * a segment must fit two beats (o + n <= 64 for byte offset o in the first beat): n <= 33 always
//     does; a wider segment at an unlucky alignment is fault 0x02 (the 24x40 LIF patch has 8-byte
//     aligned rows: offsets 0/8/16/24, two beats);
//   * pad left <= 2, hp <= 24, wp <= 2*MAXW, DENSE-like rows < 1024 per unit (index of the first
//     offending row is detected before its request is issued);
//   * three small multipliers (plane stride, channel offset, first-row offset) are written as
//     plain `*` with registered operands and results (DSP or LUT, pipeline depth is enough for both).
//
// Single clock clk (neural_clk), synchronous active-low reset (dp reset),
// control state only is reset, no latch, no # delay, no vendor primitive.

module eits_p10_source_loader #(
    parameter integer SLOTS       = 12,      // 12 (default) or 8
    parameter integer MAXW        = 20,      // words per patch row: wp <= 2*MAXW (20 = contract, 17 = all 84 nodes)
    parameter integer INIT_SWEEP  = 1,       // 1: zero both pools after every reset
    parameter integer DMA_TIMEOUT = 1024     // cycles without a returned beat -> 0x07
) (
    input  wire          clk,
    input  wire          rst_n,

    // ------------------------------------------------------------ job channel
    input  wire          sl_req_valid,
    output wire          sl_req_ready,
    input  wire [2:0]    sl_layout,
    input  wire          sl_pool,
    input  wire [63:0]   sl_gen,
    input  wire [31:0]   sl_src_base,
    input  wire [9:0]    sl_in_h,
    input  wire [9:0]    sl_in_w,
    input  wire [7:0]    sl_cbase,
    input  wire [7:0]    sl_nchan,
    input  wire [5:0]    sl_hp,
    input  wire [5:0]    sl_wp,
    input  wire [15:0]   sl_oy,
    input  wire [15:0]   sl_ox,
    output wire          sl_done_valid,
    input  wire          sl_done_ready,
    input  wire [1:0]    sl_pool_free_pulse,
    output wire          sl_init_done,
    output wire          sl_busy,

    // ------------------------------------------------------------ status
    output wire          fault,
    output wire [7:0]    fault_code,
    output wire          progress,

    // ------------------------------------------------------------ pool flags (-> hub, W4)
    output wire [1:0]    pool_mode_known,
    output wire [1:0]    pool_mode_load,
    output wire [1:0]    pool_lease_active,
    output wire [1:0]    pool_loaded,
    output wire [127:0]  pool_generation,

    // ------------------------------------------------------------ hub load port
    output wire          load_valid,
    input  wire          load_ready,
    output wire          load_pool,
    output wire [63:0]   load_lease,
    output wire [63:0]   load_a_ce,
    output wire [639:0]  load_a_row,
    output wire [127:0]  load_a_byte_enable,
    output wire [1023:0] load_a_write_data,

    // ------------------------------------------------------------ DDR requester R2
    output wire          rq_valid,
    input  wire          rq_ready,
    output wire [31:0]   rq_addr,
    output wire [7:0]    rq_beats,
    input  wire          rd_valid,
    output wire          rd_ready,
    input  wire [255:0]  rd_data,
    input  wire          rd_last,
    input  wire          rd_error
);
    localparam integer NBYTE  = 2 * MAXW;           // bytes per patch row
    localparam [5:0]   WPMAX  = NBYTE[5:0];
    localparam integer DESC_W = 26;
    localparam [3:0]   SLOTS4 = SLOTS[3:0];
    localparam [10:0]  TMO_LAST = DMA_TIMEOUT[10:0] - 11'd1;

    localparam [1:0] G_IDLE = 2'd0, G_WAIT = 2'd1, G_RUN = 2'd2, G_HDR = 2'd3;

    // =====================================================================
    // 0. fault collection (events are defined below; they act one cycle later)
    // =====================================================================
    reg        fault_q;
    reg [7:0]  fault_code_q;
    wire       ev_dma, ev_hub, ev_geom, ev_int;
    wire       fault_ev = ev_dma | ev_hub | ev_geom | ev_int;

    always @(posedge clk) begin
        if (!rst_n) begin
            fault_q      <= 1'b0;
            fault_code_q <= 8'h00;
        end else if (!fault_q && fault_ev) begin
            fault_q      <= 1'b1;
            fault_code_q <= ev_dma ? 8'h07 : ev_hub ? 8'h09 : ev_geom ? 8'h02 : 8'h0B;
        end
    end
    assign fault      = fault_q;
    assign fault_code = fault_code_q;

    // =====================================================================
    // 1. pool flag registers and reset sweep
    // =====================================================================
    reg [1:0]  f_known_q, f_lease_q, f_mload_q, f_loaded_q;
    reg [63:0] f_gen0_q, f_gen1_q;
    reg [1:0]  f_free_q;                 // pool free (compute finished), set by the pulses
    reg [1:0]  pu_q;                     // job activated on the pool and not yet committed

    assign pool_mode_known   = f_known_q;
    assign pool_mode_load    = f_mload_q;
    assign pool_lease_active = f_lease_q;
    assign pool_loaded       = f_loaded_q;
    assign pool_generation   = {f_gen1_q, f_gen0_q};

    reg        init_done_q;
    reg        sweep_q;                  // issuing sweep beats
    reg        sflush_q;                 // waiting for the last sweep beat to leave
    reg        sw_pool_q;
    reg [9:0]  sw_row_q;
    wire       sweeping = (INIT_SWEEP != 0) && sweep_q;
    assign sl_init_done = init_done_q;

    wire        act_go;                  // job activation (flags set, header pushed)
    wire        commit_fire;             // job commit (flags set, done)
    reg         g_pool_q;
    reg [63:0]  g_gen_q;
    reg         commit_pool_q;
    wire        ov_q_w;                  // registered load_valid
    wire        sweep_end = (INIT_SWEEP != 0) && sflush_q && !ov_q_w;

    always @(posedge clk) begin
        if (!rst_n) begin
            f_known_q  <= 2'b11;
            f_lease_q  <= 2'b11;
            f_mload_q  <= (INIT_SWEEP != 0) ? 2'b11 : 2'b00;
            f_loaded_q <= 2'b00;
            f_gen0_q   <= 64'd1;
            f_gen1_q   <= 64'd1;
        end else begin
            if (sweep_end) f_mload_q <= 2'b00;
            if (act_go) begin
                f_loaded_q[g_pool_q] <= 1'b0;
                f_mload_q[g_pool_q]  <= 1'b1;
                if (g_pool_q) f_gen1_q <= g_gen_q; else f_gen0_q <= g_gen_q;
            end
            if (commit_fire) begin
                f_mload_q[commit_pool_q]  <= 1'b0;
                f_loaded_q[commit_pool_q] <= 1'b1;
            end
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            init_done_q <= (INIT_SWEEP == 0);
            sweep_q     <= (INIT_SWEEP != 0);
            sflush_q    <= 1'b0;
            sw_pool_q   <= 1'b0;
            sw_row_q    <= 10'd0;
        end else if (INIT_SWEEP != 0) begin
            if (sweep_q && !fault_q) begin
                sw_row_q <= sw_row_q + 10'd1;
                if (sw_row_q == 10'd1023) begin
                    sw_pool_q <= 1'b1;
                    if (sw_pool_q) begin
                        sweep_q  <= 1'b0;
                        sflush_q <= 1'b1;
                    end
                end
            end else if (sweep_end) begin
                sflush_q    <= 1'b0;
                init_done_q <= 1'b1;
            end
        end
    end

    // =====================================================================
    // 2. request port: derived values (free-running 4-stage pipeline on the payload)
    //    The payload is held stable while sl_req_valid; every derived register below is
    //    valid 4 cycles after sl_req_valid rises (vcnt_q), which is when sl_req_ready can
    //    be raised.  A request that was presented while the generator was busy is
    //    therefore accepted without start-up bubble; accept only copies registers.
    // =====================================================================
    wire       s1_in = (sl_layout == 3'd1);
    wire       dw_in = (sl_layout == 3'd2);
    wire [9:0] pitch_in = s1_in ? {3'b000, sl_in_w[9:3]} : sl_in_w;

    // stage 1: geometry of the request from the payload
    wire        ox_neg  = sl_ox[15];
    wire [16:0] ox17    = {sl_ox[15], sl_ox};
    wire [16:0] wp17    = {11'b0, sl_wp};
    wire [16:0] inw17   = {7'b0, sl_in_w};
    wire [16:0] sum17   = ox17 + wp17;                       // ox + wp
    wire        sum_lt  = ($signed(sum17) < $signed(inw17));
    wire [16:0] x1_17   = sum_lt ? sum17 : inw17;            // min(ox+wp, in_w)
    wire [16:0] x0_17   = ox_neg ? 17'd0 : ox17;             // max(ox, 0)
    wire [16:0] ncol17  = x1_17 - x0_17;
    wire        has_col = !ncol17[16] && (ncol17 != 17'd0);
    wire [16:0] left17  = ox_neg ? (17'd0 - ox17) : 17'd0;   // columns of left padding
    wire [5:0]  n_s8    = has_col ? ncol17[5:0] : 6'd0;
    wire [5:0]  n_s1    = has_col ? ((ncol17[5:0] + 6'd7) >> 3) : 6'd0;
    wire [4:0]  nw_s8   = sl_wp[5:1] + {4'b0, sl_wp[0]};                  // ceil(wp/2)
    wire [2:0]  nw_s1   = {1'b0, sl_wp[5:4]} + {2'b0, |sl_wp[3:0]};       // ceil(wp/16)
    wire        stem_in = (sl_layout == 3'd3) || (sl_layout == 3'd4);
    wire [5:0]  nw_in   = s1_in ? {3'b0, nw_s1} : {1'b0, nw_s8};          // words written per patch row
    // Spec D.12: STEM row = 17*y_s + x_s/2, i.e. a fixed 17-word row pitch independent of wp
    // (DENSE/DW/OCR use the words-per-row pitch).
    wire [5:0]  nwp_in  = stem_in ? 6'd17 : nw_in;                        // pool row pitch
    wire [11:0] plane_in = {6'b0, sl_hp} * {6'b0, nw_in};                 // hp * words_row <= 2016
    wire [5:0]  ng_in   = {1'b0, sl_nchan[7:3]} + {5'b0, |sl_nchan[2:0]}; // ceil(nchan/8)
    wire [17:0] rows_max = {12'b0, ng_in} * {6'b0, plane_in};             // last row of the last group + 1
    wire [9:0]  xb_in   = s1_in ? {3'b000, x0_17[9:3]} : x0_17[9:0];

    // geometry limits (fault 0x02)
    wire lay_bad  = (sl_layout == 3'd7);
    wire hp_bad   = (sl_hp == 6'd0) || (sl_hp > 6'd24);
    wire wp_bad   = (sl_wp == 6'd0) || (sl_wp > WPMAX);
    wire nch_bad  = (sl_nchan == 8'd0) ||
                    (dw_in ? (sl_nchan > 8'd12) :
                     ((sl_layout == 3'd3 || sl_layout == 3'd4) ? (sl_nchan > 8'd8) : (sl_nchan > 8'd128)));
    wire left_bad = (left17 > 17'd2);
    wire s1_bad   = s1_in && ((|sl_wp[2:0]) || ox_neg || (|sl_ox[2:0]) || (|sl_in_w[2:0]));
    // DENSE/DENSE_S1 row index >= 1024 (Spec D.12): detected at accept, before the pool is touched
    wire rows_bad = ((sl_layout == 3'd0) || (sl_layout == 3'd1)) && (rows_max > 18'd1024);
    // OCR is a one-row patch by contract (Spec D.12: 1x20 / 1x12); there is no row term for hp != 1
    wire ocr_bad  = ((sl_layout == 3'd5) || (sl_layout == 3'd6)) && (sl_hp != 6'd1);
    wire geom_bad_in = lay_bad | hp_bad | wp_bad | nch_bad | left_bad | s1_bad | rows_bad | ocr_bad;

    reg         r1_dw, r1_geom_bad;
    reg [5:0]   r1_n;
    reg [4:0]   r1_nw;
    reg [5:0]   r1_nwp;
    reg [1:0]   r1_left;
    reg [9:0]   r1_xb, r1_pitch, r1_inh;
    reg [3:0]   r1_lhere;
    reg [7:0]   r1_crem;
    reg [15:0]  r1_oy;
    reg [31:0]  r1_base;
    always @(posedge clk) begin
        r1_dw       <= dw_in;
        r1_geom_bad <= geom_bad_in;
        r1_n        <= s1_in ? n_s1 : n_s8;
        r1_nw       <= s1_in ? {2'b0, nw_s1} : nw_s8;
        r1_nwp      <= nwp_in;
        r1_left     <= left17[1:0];
        r1_xb       <= xb_in;
        r1_pitch    <= pitch_in;
        r1_inh      <= sl_in_h;
        r1_lhere    <= dw_in ? sl_nchan[3:0] : ((sl_nchan >= 8'd8) ? 4'd8 : sl_nchan[3:0]);
        r1_crem     <= (dw_in || sl_nchan <= 8'd8) ? 8'd0 : (sl_nchan - 8'd8);
        r1_oy       <= sl_oy;
        r1_base     <= sl_src_base;
    end
    // channel offset cbase*in_h: operands straight from the payload (registered product)
    reg [17:0]  r1_cbih;
    always @(posedge clk) r1_cbih <= {10'b0, sl_cbase} * {8'b0, sl_in_h};

    // stage 2: plane stride in_h*pitch (bytes) and the signed row offset cbase*in_h + oy
    reg [19:0]  r2_p;
    reg [19:0]  r2_t;
    reg [9:0]   r2_pitch, r2_xb;
    reg [31:0]  r2_base;
    always @(posedge clk) begin
        r2_p     <= {10'b0, r1_inh} * {10'b0, r1_pitch};
        r2_t     <= (r1_dw ? {2'b0, r1_cbih} : 20'd0) + {{4{r1_oy[15]}}, r1_oy};
        r2_pitch <= r1_pitch;
        r2_xb    <= r1_xb;
        r2_base  <= r1_base;
    end
    // stage 3: first-row offset t * pitch of the plane/channel origin
    reg [29:0]  r3_y;
    reg [19:0]  r3_p;
    reg [9:0]   r3_xb;
    reg [31:0]  r3_base;
    wire signed [30:0] r3_ynext = $signed(r2_t) * $signed({1'b0, r2_pitch});   // 20 x 11 signed
    wire               unused_r3_ytop = r3_ynext[30];                           // |t*pitch| < 2^29
    always @(posedge clk) begin
        r3_y    <= r3_ynext[29:0];
        r3_p    <= r2_p;
        r3_xb   <= r2_xb;
        r3_base <= r2_base;
    end
    // stage 4: address of the first segment (channel cbase, patch row 0)
    reg [31:0]  r4_a0;
    always @(posedge clk) begin
        r4_a0 <= r3_base + {22'b0, r3_xb} + {{2{r3_y[29]}}, r3_y};
    end

    // vcnt_q counts the cycles the current payload has been presented; it restarts after every
    // accept (the next payload may change at the accept edge while valid stays high)
    reg [2:0]   vcnt_q;
    wire        acc_ev;
    always @(posedge clk) begin
        if (!rst_n || !sl_req_valid || acc_ev) vcnt_q <= 3'd0;
        else if (vcnt_q != 3'd4)               vcnt_q <= vcnt_q + 3'd1;
    end
    wire settled = (vcnt_q == 3'd4);

    // =====================================================================
    // 3. request generator
    // =====================================================================
    reg [1:0]   g_st_q;
    reg         g_dw_q;
    reg [4:0]   g_nw_q;
    reg [5:0]   g_nwp_q;
    reg         g_stem_q;
    reg [5:0]   g_n_q;
    reg [1:0]   g_left_q;
    reg [9:0]   g_pitch_q;
    reg [19:0]  g_p_q;
    reg [9:0]   g_inh_q;
    reg [15:0]  g_oy_q;
    reg [5:0]   g_hp_q;
    // iteration state
    reg [31:0]  g_alane_q, g_arow_q, g_agp_q;
    reg [16:0]  g_ycur_q;
    reg [4:0]   g_py_q;
    reg [3:0]   g_lane_q, g_lcnt_q, g_lhere_q;
    reg [7:0]   g_crem_q;
    reg [10:0]  g_rb_q;

    // descriptor FIFO (LUTRAM)
    (* syn_ramstyle = "registers" *) reg [DESC_W-1:0] dmem [0:31];
    reg [4:0]   d_wp_q, d_rp_q;
    reg [5:0]   d_cnt_q;
    wire        d_push, d_pop;
    wire [DESC_W-1:0] d_din;
    wire        fifo_room = (d_cnt_q <= 6'd29);

    // request register
    reg         rq_v_q;
    reg [26:0]  rq_a_q;
    reg         rq_b_q;
    wire        rq_hs   = rq_v_q && rq_ready;
    wire        rq_free = !rq_v_q || rq_ready;
    assign rq_valid = rq_v_q;
    assign rq_addr  = {rq_a_q, 5'b00000};
    assign rq_beats = {7'b0, 1'b1} + {7'b0, rq_b_q};          // 1 or 2

    // accept
    assign sl_req_ready = (g_st_q == G_IDLE) && init_done_q && !fault_q && settled;
    assign      acc_ev       = sl_req_valid && sl_req_ready;
    wire        acc_pu_bad   = acc_ev && pu_q[sl_pool];
    wire        acc_geom_bad = acc_ev && r1_geom_bad;

    // current segment properties
    wire        lane_last = (g_lcnt_q == 4'd1);
    wire        py_last   = ({1'b0, g_py_q} + 6'd1 == g_hp_q);
    wire        more_gp   = (g_crem_q != 8'd0);
    wire        seg_last  = lane_last && py_last && !more_gp;
    wire        row_ok    = !g_ycur_q[16] && ({1'b0, g_ycur_q[15:0]} < {7'b0, g_inh_q});
    wire        has_data  = row_ok && (g_n_q != 6'd0);
    wire [6:0]  osum      = {2'b00, g_alane_q[4:0]} + {1'b0, g_n_q} - 7'd1;   // o + n - 1
    wire [1:0]  o_beats   = osum[6:5];                                        // beats - 1
    wire [4:0]  unused_osum_lo = osum[4:0];
    wire        three_bt  = has_data && (o_beats == 2'd2);
    wire [1:0]  nb_g      = !has_data ? 2'd0 : (o_beats[0] ? 2'd2 : 2'd1);
    wire [6:0]  amt_g     = ((nb_g == 2'd2) ? 7'd0 : 7'd32) + {2'b00, g_alane_q[4:0]} + 7'd2
                            - {5'b0, g_left_q};
    wire        rb_bad    = !g_dw_q && (({1'b0, g_rb_q} + {5'b0, g_nwp_q}) > 12'd1024);

    // activation (flags) needs only the free pool; the header is pushed in the same cycle when the
    // descriptor FIFO has room, otherwise in G_HDR as soon as it has
    assign act_go = (g_st_q == G_WAIT) && (f_free_q[g_pool_q] || sl_pool_free_pulse[g_pool_q]) && !fault_q;
    wire   hdr_go  = ((g_st_q == G_WAIT) && act_go && fifo_room) || ((g_st_q == G_HDR) && fifo_room && !fault_q);
    wire   step_go = (g_st_q == G_RUN) && fifo_room && (nb_g == 2'd0 || rq_free) && !fault_q
                     && !three_bt && !rb_bad;

    wire [DESC_W-1:0] hdr_desc = {1'b1, 10'd0, g_pool_q, g_dw_q, g_nw_q, g_n_q, g_left_q};
    wire [DESC_W-1:0] seg_desc = {1'b0, nb_g, amt_g, g_lane_q, (g_py_q[0] & g_dw_q), g_rb_q[9:0], seg_last};
    assign d_push = hdr_go || step_go;
    assign d_din  = hdr_go ? hdr_desc : seg_desc;

    wire [31:0] arow_n = g_arow_q + {22'b0, g_pitch_q};
    wire [31:0] agp_n  = g_agp_q + {9'b0, g_p_q, 3'b000};
    wire [10:0] rb_n   = g_dw_q ? (g_py_q[0] ? (g_rb_q + {6'b0, g_nw_q}) : g_rb_q)
                                : (g_rb_q + {6'b0, g_nw_q});
    // STEM rows advance by the fixed 17-word pitch of Spec D.12; other layouts advance by words_row
    wire [10:0] rb_step = g_stem_q ? (g_rb_q + {5'b0, g_nwp_q}) : rb_n;

    wire [3:0]  lhere_nx  = (g_crem_q >= 8'd8) ? 4'd8 : g_crem_q[3:0];
    wire [7:0]  crem_nx   = (g_crem_q > 8'd8) ? (g_crem_q - 8'd8) : 8'd0;

    always @(posedge clk) begin
        if (!rst_n) begin
            g_st_q <= G_IDLE;
            rq_v_q <= 1'b0;
        end else begin
            if (rq_hs || fault_q) rq_v_q <= 1'b0;
            if (acc_ev && !r1_geom_bad && !acc_pu_bad) begin
                g_st_q <= G_WAIT;
            end else if (act_go) begin
                g_st_q <= fifo_room ? G_RUN : G_HDR;
            end else if (hdr_go) begin
                g_st_q <= G_RUN;
            end else if (step_go && seg_last) begin
                g_st_q <= G_IDLE;
            end
            if (step_go && nb_g != 2'd0) rq_v_q <= 1'b1;
        end
    end

    // job registers / iteration state (data registers, not reset)
    always @(posedge clk) begin
        if (acc_ev) begin
            g_dw_q    <= r1_dw;
            g_pool_q  <= sl_pool;
            g_gen_q   <= sl_gen;
            g_nw_q    <= r1_nw;
            g_nwp_q   <= r1_nwp;
            g_stem_q  <= stem_in;
            g_n_q     <= r1_n;
            g_left_q  <= r1_left;
            g_pitch_q <= r1_pitch;
            g_p_q     <= r3_p;
            g_inh_q   <= sl_in_h;
            g_oy_q    <= sl_oy;
            g_hp_q    <= sl_hp;
            g_alane_q <= r4_a0;
            g_arow_q  <= r4_a0;
            g_agp_q   <= r4_a0;
            g_ycur_q  <= {sl_oy[15], sl_oy};
            g_py_q    <= 5'd0;
            g_lane_q  <= 4'd0;
            g_lhere_q <= r1_lhere;
            g_lcnt_q  <= r1_lhere;
            g_crem_q  <= r1_crem;
            g_rb_q    <= 11'd0;
        end else if (step_go) begin
            if (!lane_last) begin
                g_lane_q  <= g_lane_q + 4'd1;
                g_lcnt_q  <= g_lcnt_q - 4'd1;
                g_alane_q <= g_alane_q + {12'b0, g_p_q};
            end else begin
                g_lane_q <= 4'd0;
                if (!py_last) begin
                    g_lcnt_q  <= g_lhere_q;
                    g_py_q    <= g_py_q + 5'd1;
                    g_ycur_q  <= g_ycur_q + 17'd1;
                    g_rb_q    <= rb_step;
                    g_arow_q  <= arow_n;
                    g_alane_q <= arow_n;
                end else if (more_gp) begin
                    g_lcnt_q  <= lhere_nx;
                    g_lhere_q <= lhere_nx;
                    g_crem_q  <= crem_nx;
                    g_py_q    <= 5'd0;
                    g_ycur_q  <= {g_oy_q[15], g_oy_q};
                    g_rb_q    <= rb_step;
                    g_agp_q   <= agp_n;
                    g_arow_q  <= agp_n;
                    g_alane_q <= agp_n;
                end
            end
        end
        if (step_go && nb_g != 2'd0) begin
            rq_a_q <= g_alane_q[31:5];
            rq_b_q <= (nb_g == 2'd2);
        end
    end

    // descriptor FIFO storage and counters
    always @(posedge clk) begin
        if (d_push) dmem[d_wp_q] <= d_din;
    end
    always @(posedge clk) begin
        if (!rst_n) begin
            d_wp_q  <= 5'd0;
            d_rp_q  <= 5'd0;
            d_cnt_q <= 6'd0;
        end else begin
            if (d_push) d_wp_q <= d_wp_q + 5'd1;
            if (d_pop)  d_rp_q <= d_rp_q + 5'd1;
            d_cnt_q <= d_cnt_q + {5'b0, d_push} - {5'b0, d_pop};
        end
    end

    // =====================================================================
    // 4. beat skid, segment consumer, funnel, slots
    // =====================================================================
    wire [DESC_W-1:0] hd = dmem[d_rp_q];
    wire        hd_v    = (d_cnt_q != 6'd0);
    wire        hd_hdr  = hd[DESC_W-1];
    wire [1:0]  hd_nb   = hd[24:23];
    wire [6:0]  hd_amt  = hd[22:16];
    wire [3:0]  hd_lane = hd[15:12];
    wire        hd_par  = hd[11];
    wire [9:0]  hd_rb   = hd[10:1];
    wire        hd_last = hd[0];

    // consumer job registers (loaded at header pop)
    reg         c_open_q;
    reg         cj_pool_q, cj_dw_q;
    reg [4:0]   cj_nw_q;
    reg [NBYTE-1:0] cj_bm_q;
    reg         end_pending_q;
    reg         sp_pool_q;                 // pool of the rows that sit in the slots

    // beat input: skid + bus
    reg         rdy_q;
    reg         skid_v_q;
    reg [255:0] skid_d_q;
    reg         skid_l_q;
    wire        bus_xfer = rd_valid && rdy_q;
    wire        fi_v     = skid_v_q || bus_xfer;
    wire [255:0] fi_data = skid_v_q ? skid_d_q : rd_data;
    wire        fi_last  = skid_v_q ? skid_l_q : rd_last;
    reg [255:0] b0_q;
    reg         b0_v_q;
    assign rd_ready = rdy_q;

    // slot instances
    wire [SLOTS-1:0]    s_busy, s_last, s_par, s_dw, s_hi;
    wire [SLOTS*16-1:0] s_word;
    wire [SLOTS*10-1:0] s_row;
    wire [SLOTS-1:0]    slot_ld;
    wire [SLOTS-1:0]    slot_rdy   = ~s_busy | s_last;
    wire                slots_busy = |s_busy;

    wire [3:0]  hd_slot = (SLOTS == 8) ? {1'b0, hd_lane[2:0]} : hd_lane;
    wire        hd_hi   = (SLOTS == 8) && hd_lane[3];
    wire        slot_range_bad = (hd_slot >= SLOTS4);
    wire [SLOTS-1:0] slot_hit;                 // one-hot: the slot of the head segment
    wire        sel_rdy = |(slot_rdy & slot_hit);

    wire        c_seg     = hd_v && !hd_hdr && c_open_q;
    wire        can_place = sel_rdy && !end_pending_q && !fault_q;
    wire        hdr_pop   = hd_v && hd_hdr && !c_open_q && !fault_q;
    reg         take, place, pop_seg;
    always @* begin
        take    = 1'b0;
        place   = 1'b0;
        pop_seg = 1'b0;
        if (fault_q) begin
            take = fi_v;                                   // drain the return path
        end else if (c_seg) begin
            case (hd_nb)
                2'd0: begin
                    place   = can_place;
                    pop_seg = can_place;
                end
                2'd1: begin
                    place   = can_place && fi_v;
                    take    = place;
                    pop_seg = place;
                end
                default: begin
                    if (!b0_v_q) begin
                        take = fi_v;
                    end else begin
                        place   = can_place && fi_v;
                        take    = place;
                        pop_seg = place;
                    end
                end
            endcase
        end
    end
    assign d_pop = hdr_pop || pop_seg;

    // funnel: 66-byte window, 7-stage byte barrel shifter, byte mask
    wire [527:0] fw0 = {fi_data, b0_q, 16'h0000};
    wire [527:0] fw1 = hd_amt[6] ? {512'h0, fw0[527:512]} : fw0;
    wire [527:0] fw2 = hd_amt[5] ? {256'h0, fw1[527:256]} : fw1;
    wire [527:0] fw3 = hd_amt[4] ? {128'h0, fw2[527:128]} : fw2;
    wire [527:0] fw4 = hd_amt[3] ? {64'h0,  fw3[527:64]}  : fw3;
    wire [527:0] fw5 = hd_amt[2] ? {32'h0,  fw4[527:32]}  : fw4;
    wire [527:0] fw6 = hd_amt[1] ? {16'h0,  fw5[527:16]}  : fw5;
    wire [527:0] fw7 = hd_amt[0] ? {8'h0,   fw6[527:8]}   : fw6;
    wire [NBYTE-1:0] bm_eff = (hd_nb != 2'd0) ? cj_bm_q : {NBYTE{1'b0}};
    wire [527-16*MAXW:0] unused_fw7_hi = fw7[527:16*MAXW];
    wire [16*MAXW-1:0] seg_d;
    genvar gb;
    generate
        for (gb = 0; gb < NBYTE; gb = gb + 1) begin : g_mask
            assign seg_d[8*gb +: 8] = fw7[8*gb +: 8] & {8{bm_eff[gb]}};
        end
    endgenerate

    // header -> mask of live bytes [left, left+n): thermometer decode of hi = left+n
    // (bit k set when hi > k, built from a 3-bit/3-bit split: no comparator chains)
    // with the first `left` bytes cleared.
    wire [1:0]  hh_left = hd[1:0];
    wire [5:0]  hh_n    = hd[7:2];
    wire [6:0]  hh_hi   = {1'b0, hh_n} + {5'b0, hh_left};
    wire [3:0]  hi_q    = hh_hi[6:3];                    // 0..5
    wire [2:0]  hi_r    = hh_hi[2:0];
    wire [NBYTE-1:0] th_hi;
    genvar gk;
    generate
        for (gk = 0; gk < NBYTE; gk = gk + 1) begin : g_bm
            localparam [3:0] KQ = {1'b0, gk[5:3]};
            localparam [2:0] KR = gk[2:0];
            if (gk % 8 == 7) begin : g_top
                assign th_hi[gk] = (hi_q > KQ);
            end else begin : g_mid
                assign th_hi[gk] = (hi_q > KQ) || ((hi_q == KQ) && (hi_r > KR));
            end
        end
    endgenerate
    wire [NBYTE-1:0] bm_next = {th_hi[NBYTE-1:2], th_hi[1] & (hh_left < 2'd2), th_hi[0] & (hh_left == 2'd0)};

    // beat accounting / consumer state
    wire        last_exp = (hd_nb == 2'd1) || ((hd_nb == 2'd2) && b0_v_q);
    wire        beat_bad = c_seg && take && !fault_q && (fi_last != last_exp);

    always @(posedge clk) begin
        if (!rst_n) begin
            rdy_q         <= 1'b1;
            skid_v_q      <= 1'b0;
            b0_v_q        <= 1'b0;
            c_open_q      <= 1'b0;
            end_pending_q <= 1'b0;
        end else begin
            rdy_q    <= fault_q || !fi_v || take;
            skid_v_q <= fi_v && !take && !fault_q;
            if (take && c_seg && (hd_nb == 2'd2) && !b0_v_q) b0_v_q <= 1'b1;
            else if (place)                                  b0_v_q <= 1'b0;
            if (hdr_pop)                 c_open_q <= 1'b1;
            else if (place && hd_last)   c_open_q <= 1'b0;
            if (place && hd_last)        end_pending_q <= 1'b1;
            else if (commit_fire)        end_pending_q <= 1'b0;
        end
    end
    always @(posedge clk) begin
        if (fi_v && !take && !skid_v_q) begin
            skid_d_q <= rd_data;
            skid_l_q <= rd_last;
        end
        if (take) b0_q <= fi_data;
        if (hdr_pop) begin
            cj_pool_q <= hd[14];
            cj_dw_q   <= hd[13];
            cj_nw_q   <= hd[12:8];
            cj_bm_q   <= bm_next;
        end
        if (place) begin
            sp_pool_q     <= cj_pool_q;
            commit_pool_q <= cj_pool_q;
        end
    end

    genvar gs;
    generate
        for (gs = 0; gs < SLOTS; gs = gs + 1) begin : g_slot
            localparam [3:0] GS4 = gs;
            assign slot_hit[gs] = (hd_slot == GS4);
            assign slot_ld[gs]  = place && slot_hit[gs];
            eits_p10_source_loader_slot #(.MAXW(MAXW)) u_slot (
                .clk(clk), .rst_n(rst_n),
                .ld(slot_ld[gs]),
                .ld_data(seg_d),
                .ld_row(hd_rb),
                .ld_nw(cj_nw_q),
                .ld_par(hd_par),
                .ld_dw(cj_dw_q),
                .ld_hi(hd_hi),
                .busy(s_busy[gs]),
                .last(s_last[gs]),
                .word(s_word[gs*16 +: 16]),
                .row(s_row[gs*10 +: 10]),
                .par(s_par[gs]),
                .dw(s_dw[gs]),
                .hi(s_hi[gs])
            );
        end
    endgenerate

    // =====================================================================
    // 5. per-unit merge and the registered hub load bus
    // =====================================================================
    wire [31:0]  m_ce, m_conf;
    wire [511:0] m_dat;
    wire [319:0] m_row;
    genvar gu;
    generate
        for (gu = 0; gu < 32; gu = gu + 1) begin : g_unit
            localparam integer LD    = gu / 4;
            localparam integer HAS_D = (((gu % 4) == 0) && (LD < 8)) ? 1 : 0;
            localparam integer LW    = gu / 2;
            localparam integer HAS_W = (gu < 24) ? 1 : 0;
            localparam integer SW    = LW % SLOTS;
            localparam         PAR_U = (gu % 2) == 1;
            localparam         HI_U  = (SLOTS == 8) && (LW >= 8);
            wire        ce_d, ce_w;
            wire [15:0] w_d,  w_w;
            wire [9:0]  r_d,  r_w;
            if (HAS_D != 0) begin : g_d
                assign ce_d = s_busy[LD] & ~s_dw[LD];
                assign w_d  = s_word[LD*16 +: 16];
                assign r_d  = s_row[LD*10 +: 10];
            end else begin : g_nd
                assign ce_d = 1'b0;
                assign w_d  = 16'd0;
                assign r_d  = 10'd0;
            end
            if (HAS_W != 0) begin : g_w
                assign ce_w = s_busy[SW] & s_dw[SW] & (s_par[SW] == PAR_U) & (s_hi[SW] == HI_U);
                assign w_w  = s_word[SW*16 +: 16];
                assign r_w  = s_row[SW*10 +: 10];
            end else begin : g_nw
                assign ce_w = 1'b0;
                assign w_w  = 16'd0;
                assign r_w  = 10'd0;
            end
            assign m_ce[gu]           = ce_d | ce_w;
            assign m_conf[gu]         = ce_d & ce_w;
            assign m_dat[gu*16 +: 16] = (w_d & {16{ce_d}}) | (w_w & {16{ce_w}});
            assign m_row[gu*10 +: 10] = ce_w ? r_w : r_d;
        end
    endgenerate

    reg         ov_q, op_q;
    reg [63:0]  ce_q;
    reg [319:0] rows_q;
    reg [511:0] data_q;
    reg [63:0]  lease_q;
    wire        pool_sel = sweeping ? sw_pool_q : sp_pool_q;
    wire [31:0] ce_all   = sweeping ? 32'hFFFF_FFFF : m_ce;
    wire        ov_d     = (sweeping || slots_busy) && !fault_q;
    assign ov_q_w = ov_q;

    // Units 25,26,27,29,30,31 are never written by a layout (data constant 0, row
    // 0); only the reset sweep addresses them.
    always @(posedge clk) begin
        if (!rst_n) begin
            ov_q <= 1'b0;
            op_q <= 1'b0;
            ce_q <= 64'd0;
        end else begin
            ov_q <= ov_d;
            op_q <= pool_sel;
            ce_q <= ov_d ? (pool_sel ? {ce_all, 32'd0} : {32'd0, ce_all}) : 64'd0;
        end
    end
    always @(posedge clk) begin
        rows_q  <= sweeping ? {32{sw_row_q}} : m_row;
        data_q  <= m_dat;
        lease_q <= pool_sel ? f_gen1_q : f_gen0_q;
    end

    assign load_valid         = ov_q;
    assign load_pool          = op_q;
    assign load_lease         = lease_q;
    assign load_a_ce          = ce_q;
    assign load_a_row         = {rows_q, rows_q};
    assign load_a_byte_enable = {64{2'b11}};
    assign load_a_write_data  = {data_q, data_q};

    // =====================================================================
    // 6. commit, done queue, free pulses, outstanding / timeout accounting
    // =====================================================================
    assign commit_fire = end_pending_q && !slots_busy && !ov_q && !fault_q;

    reg [1:0] done_q;
    wire      done_pop = sl_done_valid && sl_done_ready;
    assign sl_done_valid = (done_q != 2'd0);
    always @(posedge clk) begin
        if (!rst_n) done_q <= 2'd0;
        else        done_q <= done_q + {1'b0, commit_fire} - {1'b0, done_pop};
    end
    wire done_ovf = commit_fire && (done_q == 2'd3) && !done_pop;

    always @(posedge clk) begin
        if (!rst_n) begin
            f_free_q <= 2'b00;
            pu_q     <= 2'b00;
        end else begin
            f_free_q[0] <= (f_free_q[0] | sl_pool_free_pulse[0]) & ~(act_go && !g_pool_q);
            f_free_q[1] <= (f_free_q[1] | sl_pool_free_pulse[1]) & ~(act_go &&  g_pool_q);
            pu_q[0]     <= (pu_q[0] | (act_go && !g_pool_q)) & ~(commit_fire && !commit_pool_q);
            pu_q[1]     <= (pu_q[1] | (act_go &&  g_pool_q)) & ~(commit_fire &&  commit_pool_q);
        end
    end
    wire free_bad = (sl_pool_free_pulse[0] && pu_q[0] && !(commit_fire && !commit_pool_q)) ||
                    (sl_pool_free_pulse[1] && pu_q[1] && !(commit_fire &&  commit_pool_q));

    reg [5:0]  outst_q;
    reg [10:0] tmo_q;
    wire       out_dec = bus_xfer && rd_last;
    wire       stray   = bus_xfer && (outst_q == 6'd0);
    wire       tmo_hit = (outst_q != 6'd0) && !rd_valid && (tmo_q == TMO_LAST);
    always @(posedge clk) begin
        if (!rst_n) begin
            outst_q <= 6'd0;
            tmo_q   <= 11'd0;
        end else begin
            outst_q <= outst_q + {5'b0, rq_hs} - {5'b0, out_dec};
            if (outst_q != 6'd0 && !rd_valid) tmo_q <= tmo_q + 11'd1;
            else                              tmo_q <= 11'd0;
        end
    end

    // consistency events
    wire fifo_bad = d_push && (d_cnt_q == 6'd32) && !d_pop;
    wire hdr_bad  = hd_v && !fault_q && ((hd_hdr && c_open_q) || (!hd_hdr && !c_open_q));
    assign ev_dma  = (bus_xfer && rd_error) || tmo_hit;
    assign ev_hub  = ov_q && !load_ready;
    assign ev_geom = acc_geom_bad || (g_st_q == G_RUN && !fault_q && (three_bt || rb_bad));
    assign ev_int  = (|m_conf) || stray || beat_bad || acc_pu_bad || free_bad || done_ovf ||
                     fifo_bad || hdr_bad || (c_seg && slot_range_bad);

    // =====================================================================
    // 7. status
    // =====================================================================
    reg prog_q;
    always @(posedge clk) begin
        if (!rst_n) prog_q <= 1'b0;
        else        prog_q <= rq_hs || bus_xfer || ov_q || acc_ev || act_go || commit_fire;
    end
    assign progress = prog_q;
    assign sl_busy  = (g_st_q != G_IDLE) || (d_cnt_q != 6'd0) || c_open_q || end_pending_q ||
                      slots_busy || ov_q || (done_q != 2'd0);
endmodule
