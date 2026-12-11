// eits_p10_conv_parent - compact P10 parent adapter (variant of the
// canonical eits_conv_parent_adapter).
//
// The canonical parent spends 31,888 LUT on the full proof/release intrinsic
// checkers.  The P10 record bundle is generated and checked by
// tools/gen_p10_records.py (--check --check-identity-overlay), so the top only
// needs the setup/release handshake and the PLAN stream for
// eits_conv_tile_controller.  This module keeps the canonical command and plan
// semantics and drops the duplicate proof checker (CR-P0-05).  It never reads
// the proof record (engine contract IF-A S3.3 / S9 A-REL): the pool geometry
// of the plan stream (plane_words) is derived from the latched command.  The
// proof_record port is kept so that the port list stays that of the canonical
// subset; its value is ignored and it may be tied to 0 or left unknown.
// proof_valid only pairs with setup_valid.
//
// Handshake (phases as built; setup_ready is idle-only, RTL Plan F9: the
// parent ignores setup in RET, so it must not advertise ready there):
//   IDLE : setup_ready=1.  setup_valid && proof_valid latches the command (one-
//          cycle pulses are enough, the inputs may change afterwards);
//          setup_valid without proof_valid raises the sticky `fault`.
//          setup/proof offered in any other phase are ignored (a held valid is
//          taken when the parent is idle again).
//   CMD  : conv_cmd_valid until conv_cmd_ready.
//   PLAN : DENSE (conv_kind 0) emits one PLAN record per (pixel, K block),
//          pixels*K records in raster order, advancing on
//          conv_plan_valid && conv_plan_ready and dropping conv_plan_valid in
//          the cycle after the last record.  Other kinds keep no plan (one
//          cycle in PLAN).
//   DONE : waits for conv_done_valid, which must be a pulse (or level) seen
//          while the parent is in DONE: the parent has no conv_done_ready, the
//          controller done_ready is tied 1 (S1.5 W12).  A done seen in any
//          other phase is ignored.
//   RET  : release_ready=1 until release_valid, then back to IDLE.
//
// PLAN record (285 bit, identical to eits_conv_parent_adapter lines 687-691):
//   {tail, s1, selector, row_b, row_a, depth_b, depth_a, index,
//    source_lease, source_generation, job, plan_base}
//   index    = (py*tile_w + px)*K + k
//   tail     = (k == K-1) ? last_k_mask : 16'hFFFF
//   word_a   = 2*k*plane_words + pw,  word_b = word_a + plane_words
//   pw       = py*words_row + (s1 ? px>>4 : px>>1)
//   row/depth= word[9:0] / word[11:10], zeroed when its half of `tail` is 0
//   selector = s1 ? px[3:0] : px[0]
//   s1       = command bit 1898 (dense_packed_s1, proof layout 1)
//   plane_words = tile_h * words_row, words_row = ceil(tile_w/2) (S8) or
//                 ceil(tile_w/16) (S1; 1 for the legal tile_w <= 16), Spec D.12;
//                 taken from the latched command (tile_h cmd[2392:2389],
//                 tile_w cmd[2409:2405], s1 cmd[1898]) in the first P_CMD cycle,
//                 equal to the plane_words field of the canonical proof for
//                 every legal command (the canonical proof check requires
//                 plane == patch_h * words_row).
// conv_plan_record is a don't-care while conv_plan_valid is low (the canonical
// parent drives 0 there; the real controller qualifies every use).
// The pixel word `pw` is advanced incrementally: it steps by one at every
// pixel whose successor starts a new 16-bit pool word (px odd, or px==15 for
// S1) or a new row, which equals py*words_row + (px>>sh) for every legal
// geometry (words_row == ceil(tile_w / 2^sh)), so no row base register, row
// multiplier or index limit is needed (the only product is the 4 x 4 bit
// plane_words = tile_h * words_row of the latched command).
//
// Geometry limits of a legal DENSE command (canonical command_intrinsic_bad):
// tile_h<=8, tile_w<=16, K<=8, pixels*K<=1024, so the cursors below are sized
// 3/4/3 bit, the index 10 bit and the pool word 12 bit.
module eits_p10_conv_parent #(
    parameter SHARE_STATIC_CMD = 1'b0
) (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         setup_valid,
    input  wire [3311:0] setup_command,
    input  wire         proof_valid,
    input  wire [2548:0] proof_record,

    input  wire         conv_cmd_ready,
    input  wire         conv_plan_ready,
    input  wire         conv_done_valid,

    input  wire         release_valid,

    output wire         setup_ready,
    output wire         conv_cmd_valid,
    output wire [3311:0] conv_cmd_record,
    output wire         conv_cmd_registry_valid,
    output wire         conv_plan_valid,
    output wire [284:0] conv_plan_record,
    output wire         conv_plan_certified,
    output wire         release_ready,
    output wire         command_accepted,
    output wire         fault
);
    localparam [2:0] P_IDLE = 3'd0,
                     P_CMD  = 3'd1,
                     P_PLAN = 3'd2,
                     P_DONE = 3'd3,
                     P_RET  = 3'd4;

    reg [2:0]    phase_q;
    (* syn_preserve = 1 *) reg [15:0] p_idle_q;
    /* verilator lint_off UNUSEDSIGNAL */
    reg [3311:0] cmd_q;
    /* verilator lint_on UNUSEDSIGNAL */
    reg          fault_q;

    // Static template / node-constant fields from eits_p10_node_exec can be
    // bypassed directly from setup_command while per-tile fields remain latched.
    wire [3311:0] eff_cmd = SHARE_STATIC_CMD ? {
        cmd_q[3311:2524],
        setup_command[2523:2460],
        cmd_q[2459:2448],
        setup_command[2447:2446],
        cmd_q[2445:2437],
        setup_command[2436:2410],
        cmd_q[2409:2405],
        setup_command[2404:2393],
        cmd_q[2392:2389],
        setup_command[2388:2383],
        cmd_q[2382:2373],
        setup_command[2372:2367],
        cmd_q[2366:2357],
        setup_command[2356:2317],
        cmd_q[2316:2309],
        setup_command[2308:2189],
        cmd_q[2188:2157],
        setup_command[2156:1898],
        cmd_q[1897],
        setup_command[1896:1797],
        cmd_q[1796:1765],
        setup_command[1764],
        cmd_q[1763],
        setup_command[1762:1724],
        cmd_q[1723:1714],
        setup_command[1713:0]
    } : cmd_q;

    // PLAN cursors (cleared when the command is latched).
    reg [3:0]    px_q;        // pixel column in the tile
    reg [2:0]    py_q;        // pixel row in the tile
    reg [2:0]    k_q;         // K block of the current pixel
    reg [9:0]    idx_q;       // PLAN record index
    reg [11:0]   pw_q;        // pool word of the current pixel (k = 0)
    reg [11:0]   wa_q;        // pool word A of the current record
    reg [11:0]   wb_q;        // pre-registered pool word B (wa_q + plane_q)
    reg [6:0]    plane_q;     // plane_words of the latched command (<= 8 * 8)

    // Command fields (INTEGRATION_ADDENDUM section 2, descriptor at [2555:2221]).
    wire        dense     = (eff_cmd[1861:1860] == 2'd0);
    wire        s1        = eff_cmd[1898];                // dense_packed_s1
    wire [3:0]  k_blocks  = eff_cmd[1743:1740];           // K <= 8 for DENSE
    wire [15:0] last_mask = eff_cmd[1762:1747];
    wire [3:0]  tile_h    = eff_cmd[2392:2389];           // descriptor[171:168]
    wire [4:0]  tile_w    = eff_cmd[2409:2405];           // descriptor[188:184]

    // plane_words = tile_h * words_row (Spec D.12), from the latched command;
    // legal tile_h <= 8 and tile_w <= 16 give words_row <= 8 and plane <= 64
    wire [3:0]  words_row = s1 ? 4'd1 : (tile_w[4:1] + {3'd0, tile_w[0]});
    wire [6:0]  plane_c   = tile_h * words_row;

    wire last_k  = ({1'b0, k_q}  + 4'd1 == k_blocks);
    wire last_px = ({1'b0, px_q} + 5'd1 == tile_w);
    wire last_py = ({1'b0, py_q} + 4'd1 == tile_h);
    wire word_boundary = s1 ? (px_q == 4'd15) : px_q[0];

    wire [15:0] plan_tail = last_k ? last_mask : 16'hFFFF;
    wire        use_a     = |plan_tail[7:0];
    wire        use_b     = |plan_tail[15:8];
    wire [11:0] word_a    = wa_q;
    wire [11:0] word_b    = wb_q;
    wire [3:0]  selector  = s1 ? px_q : {3'd0, px_q[0]};

    wire [11:0] pw_next    = pw_q + {11'd0, (last_px | word_boundary)};
    wire [11:0] wa_next_k  = wa_q + {4'd0, plane_q, 1'b0};
    wire [11:0] wb_next_px = pw_next + {5'd0, plane_q};
    wire [11:0] wb_next_k  = wa_next_k + {5'd0, plane_q};

    wire plan_v    = (phase_q == P_PLAN) && dense;
    wire plan_fire = plan_v && conv_plan_ready;
    wire latch_cmd = (phase_q == P_IDLE) && setup_valid && proof_valid;

    assign conv_cmd_valid       = (phase_q == P_CMD);
    assign conv_cmd_record      = eff_cmd;
    assign conv_cmd_registry_valid = (phase_q != P_IDLE);
    assign conv_plan_valid      = plan_v;
    assign conv_plan_certified  = plan_v;
    assign conv_plan_record     = {plan_tail,
                                   s1,
                                   selector,
                                   use_b ? word_b[9:0]   : 10'd0,   // row_b
                                   use_a ? word_a[9:0]   : 10'd0,   // row_a
                                   use_b ? word_b[11:10] : 2'd0,    // depth_b
                                   use_a ? word_a[11:10] : 2'd0,    // depth_a
                                   6'd0, idx_q,                     // index
                                   eff_cmd[1575:1512],   // source lease
                                   eff_cmd[1827:1764],   // source generation
                                   eff_cmd[63:0],        // job
                                   eff_cmd[95:64]};      // plan base
    assign setup_ready          = (phase_q == P_IDLE);
    assign release_ready        = (phase_q == P_RET);
    assign command_accepted     = (phase_q == P_PLAN) ||
                                  (phase_q == P_DONE) ||
                                  (phase_q == P_RET);
    assign fault                = fault_q;

    // The proof record is not consumed (CR-P0-05, IF-A S3.3).
    wire [2548:0] unused_proof_record = proof_record;

    // Partition cmd_q write-enable across 16 preserved p_idle_q bits (different
    // per-bit combinational terms during reset prevent deduplication) so each
    // latch_cmd_k fans out to <= 208 FFs and never promotes to LW/PRIMARY.
    genvar cg;
    generate
        for (cg = 0; cg < 32; cg = cg + 1) begin : g_cmd_slice
            localparam integer LO = cg * 104;
            localparam integer W  = (cg == 31) ? 88 : 104;
            (* syn_keep = 1 *) wire latch_cmd_k = p_idle_q[cg >> 1] && setup_valid && proof_valid;
            always @(posedge clk) begin
                if (latch_cmd_k)
                    cmd_q[LO +: W] <= setup_command[LO +: W];
            end
        end
    endgenerate

    reg [2:0] phase_nxt;
    always @* begin
        phase_nxt = phase_q;
        if (!rst_n) begin
            phase_nxt = P_IDLE;
        end else begin
            case (phase_q)
                P_IDLE: if (latch_cmd) phase_nxt = P_CMD;
                P_CMD:  if (conv_cmd_ready) phase_nxt = P_PLAN;
                P_PLAN: begin
                    if (!dense) phase_nxt = P_DONE;
                    else if (plan_fire && last_k && last_px && last_py) phase_nxt = P_DONE;
                end
                P_DONE: if (conv_done_valid) phase_nxt = P_RET;
                P_RET:  if (release_valid) phase_nxt = P_IDLE;
                default: phase_nxt = P_IDLE;
            endcase
        end
    end

    always @(posedge clk) begin
        phase_q  <= phase_nxt;
        p_idle_q <= {16{(phase_nxt == P_IDLE)}};
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            fault_q <= 1'b0;
            px_q    <= 4'd0;
            py_q    <= 3'd0;
            k_q     <= 3'd0;
            idx_q   <= 10'd0;
            pw_q    <= 12'd0;
            wa_q    <= 12'd0;
            wb_q    <= 12'd0;
            plane_q <= 7'd0;
        end else begin
            case (phase_q)
                P_IDLE: begin
                    if (setup_valid && !proof_valid) begin
                        // The bundle is generated as a pair.  A setup
                        // without proof is a protocol fault.
                        fault_q <= 1'b1;
                    end
                    if (latch_cmd) begin
                        px_q    <= 4'd0;
                        py_q    <= 3'd0;
                        k_q     <= 3'd0;
                        idx_q   <= 10'd0;
                        pw_q    <= 12'd0;
                        wa_q    <= 12'd0;
                        wb_q    <= 12'd0;
                    end
                end
                P_CMD: begin
                    // cmd_q is stable from the first P_CMD cycle on, so plane_q
                    // is valid in the first P_PLAN cycle at the latest.
                    plane_q <= plane_c;
                    wb_q    <= {5'd0, plane_c};
                end
                P_PLAN: begin
                    if (dense && plan_fire) begin
                        idx_q <= idx_q + 10'd1;
                        if (last_k) begin
                            // next pixel (raster order)
                            k_q  <= 3'd0;
                            pw_q <= pw_next;
                            wa_q <= pw_next;
                            wb_q <= wb_next_px;
                            if (last_px) begin
                                px_q <= 4'd0;
                                py_q <= py_q + 3'd1;
                            end else begin
                                px_q <= px_q + 4'd1;
                            end
                        end else begin
                            // next K block of the same pixel
                            k_q  <= k_q + 3'd1;
                            wa_q <= wa_next_k;
                            wb_q <= wb_next_k;
                        end
                    end
                end
                default: ;
            endcase
        end
    end
endmodule
