// eits_p10_lif_state_ddr - DDR-backed 64 x 960 x S16 LIF state store for P10 (0 BSRAM).
//
// Replaces canonical eits_lif_state_store_guarded (64 DPBs) in eits_p10_lif_exec.v by
// keeping the LIF state map in the reserved 256 KiB DDR shadow region
// LIF_SHADOW_BASE = 32'h1040_0000..0x1043_FFFF (max offset {3'd5, 10'd959, 5'd0} = 0x2FBE0).
//
// Each pixel vector (up to 12 lanes x 16 bits = 192 bits) occupies the low 192 bits of one
// 256-bit DDR beat at address:
//   LIF_SHADOW_BASE | {14'd0, group[2:0], pixel[9:0], 5'd0}
// An 8-vector register cache (8 x 192b = 1,536 FFs, MR-3 compliant, 0 BSRAM) buffers one
// 8-pixel burst (pixels 8k..8k+7).  Since 960 = 120 * 8 and vectors advance strictly in
// raster order (group 0..5, pixel 0..959):
//   * Cold frames issue 0 DDR reads (old_state = 0).
//   * Warm frames fetch 8 beats once on pixel[2:0] == 0 and serve pixels 0..7 from cache.
//   * Every block flushes 8 beats to DDR on update of pixel[2:0] == 7 before next PH_READ.
//   * Preserves BEGIN/COMMIT/ABORT/INVALIDATE ownership, fault/abort recovery, and
//     in-place non-rollback semantics (any abort/fault forces next BEGIN cold).
module eits_p10_lif_state_ddr #(
    parameter        GLOBAL_GUARD    = 1'b1,
    parameter [31:0] LIF_SHADOW_BASE = 32'h1040_0000
) (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         cmd_valid,
    output wire         cmd_ready,
    input  wire [1:0]   cmd_op,
    input  wire [31:0]  cmd_tag,
    input  wire [31:0]  cmd_epoch,
    input  wire [63:0]  cmd_frame,
    input  wire         cmd_force_cold,
    output wire         cmd_reply_valid,
    input  wire         cmd_reply_ready,
    output wire [1:0]   cmd_reply_op,
    output wire [31:0]  cmd_reply_tag,
    output wire [2:0]   cmd_reply_error,
    output wire         cmd_reply_warm,

    input  wire         req_valid,
    output wire         req_ready,
    input  wire [2:0]   req_group,
    input  wire [9:0]   req_pixel,
    input  wire [31:0]  req_tag,
    output wire         old_valid,
    input  wire         old_ready,
    output wire [191:0] old_state,
    output wire [2:0]   old_group,
    output wire [9:0]   old_pixel,
    output wire [31:0]  old_tag,
    output wire [11:0]  old_tail_mask,
    output wire         old_state_valid,

    input  wire         update_valid,
    output wire         update_ready,
    input  wire [191:0] update_state,
    input  wire [31:0]  update_tag,
    input  wire [11:0]  update_error,

    output wire         global_state_valid,
    output wire         transaction_active,
    output wire         transaction_warm,
    output wire [12:0]  completed_vectors,
    output wire         fault,

    input  wire         guard_failed,
    input  wire         guard_kill,

    output wire         candidate_req_ready,
    output wire         candidate_old_valid,
    output wire         candidate_update_ready,
    output wire         owner_active,
    output wire [31:0]  owner_epoch,
    output wire [63:0]  owner_frame,
    output wire [1:0]   owner_phase,
    output wire [12:0]  owner_completed,

    // DDR R4/W3 8-beat burst interface
    output reg          ddr_rq_valid,
    input  wire         ddr_rq_ready,
    output reg  [31:0]  ddr_rq_addr,
    output wire [7:0]   ddr_rq_beats,
    input  wire         ddr_rd_valid,
    output wire         ddr_rd_ready,
    input  wire [255:0] ddr_rd_data,
    input  wire         ddr_rd_last,
    input  wire         ddr_rd_error,

    output reg          ddr_wq_valid,
    input  wire         ddr_wq_ready,
    output reg  [31:0]  ddr_wq_addr,
    output wire [255:0] ddr_wq_data,
    output wire [31:0]  ddr_wq_mask,
    output wire         ddr_wq_last,
    input  wire         ddr_wr_done,
    input  wire         ddr_wr_err,

    output wire         ddr_busy,
    output wire         ddr_dma_err,
    output wire         ddr_proto_err
);
    localparam [1:0] OP_BEGIN      = 2'd0;
    localparam [1:0] OP_COMMIT     = 2'd1;
    localparam [1:0] OP_ABORT      = 2'd2;
    localparam [1:0] OP_INVALIDATE = 2'd3;

    localparam [2:0] ERR_NONE           = 3'd0;
    localparam [2:0] ERR_BEGIN_ACTIVE   = 3'd1;
    localparam [2:0] ERR_BEGIN_IDENTITY = 3'd2;
    localparam [2:0] ERR_NO_OWNER       = 3'd3;
    localparam [2:0] ERR_OWNER          = 3'd4;
    localparam [2:0] ERR_INCOMPLETE     = 3'd5;

    // External 2-bit phase keeps canonical encoding (0=READ, 1=PENDING, 2=REPLY, 3=UPDATE);
    // internal 3-bit st_phase distinguishes PH_FETCH (1) and PH_FLUSH (4).
    localparam [2:0] ST_READ    = 3'd0;
    localparam [2:0] ST_FETCH   = 3'd1;
    localparam [2:0] ST_REPLY   = 3'd2;
    localparam [2:0] ST_UPDATE  = 3'd3;
    localparam [2:0] ST_FLUSH   = 3'd4;

    reg         sticky_fault;
    reg         ddr_dma_err_q;
    reg         ddr_proto_err_q;
    reg         active;
    reg         warm_snapshot;
    reg         map_valid;
    reg  [2:0]  st_phase;
    reg  [31:0] owner_epoch_q;
    reg  [63:0] owner_frame_q;
    reg         begun_valid;
    reg  [31:0] begun_epoch;
    reg  [63:0] begun_frame;
    reg  [31:0] committed_epoch;
    reg  [63:0] committed_frame_next;
    reg         committed_frame_not_max;
    reg  [2:0]  sequence_group;
    reg  [9:0]  sequence_pixel;
    reg  [12:0] written_vectors;
    reg         all_written;

    reg         control_valid;
    reg  [1:0]  control_op;
    reg  [31:0] control_tag;
    reg  [2:0]  control_error;
    reg         control_warm;
    reg  [2:0]  held_group;
    reg  [9:0]  held_pixel;
    reg  [31:0] held_tag;

    // 8-vector cache in unshifted FFs (128x8 + 64x8 = 1,536 FFs; frees 4 syn / up to 8 P&R BSRAMs).
    (* syn_ramstyle = "registers" *) reg [127:0] cache_vec_mem [0:7];
    (* syn_ramstyle = "registers" *) reg [63:0]  cache_hi_mem  [0:7];
    reg  [127:0] cache_rdata_q;
    reg  [63:0]  cache_hi_rdata_q;
    reg  [2:0]  ddr_idx_q;
    reg         flush_wait_done_q;

    wire global_stop = (GLOBAL_GUARD != 0) && (guard_failed || guard_kill);
    wire private_run = rst_n && !sticky_fault && !((GLOBAL_GUARD != 0) && guard_failed);
    wire control_capacity = !control_valid || cmd_reply_ready;
    wire candidate_cmd_ready_w = private_run && control_capacity;
    wire candidate_cmd_fire_w  = cmd_valid && candidate_cmd_ready_w;
    wire cancel_fire_w         = candidate_cmd_fire_w && ((cmd_op == OP_ABORT) || (cmd_op == OP_INVALIDATE));

    wire begin_warm = map_valid && committed_frame_not_max && !cmd_force_cold &&
                      (cmd_epoch == committed_epoch) && (cmd_frame == committed_frame_next);
    // Split 64-bit <= into 4x16-bit parallel comparisons to halve ALU carry chain delay.
    wire frame_lt3 = (cmd_frame[63:48] < begun_frame[63:48]);
    wire frame_eq3 = (cmd_frame[63:48] == begun_frame[63:48]);
    wire frame_lt2 = (cmd_frame[47:32] < begun_frame[47:32]);
    wire frame_eq2 = (cmd_frame[47:32] == begun_frame[47:32]);
    wire frame_lt1 = (cmd_frame[31:16] < begun_frame[31:16]);
    wire frame_eq1 = (cmd_frame[31:16] == begun_frame[31:16]);
    wire frame_le0 = (cmd_frame[15:0]  <= begun_frame[15:0]);
    wire cmd_frame_le_begun = frame_lt3 || (frame_eq3 && (frame_lt2 || (frame_eq2 && (frame_lt1 || (frame_eq1 && frame_le0)))));
    wire begin_identity_hit = begun_valid && (cmd_epoch == begun_epoch) && cmd_frame_le_begun;
    wire commit_complete = all_written && (written_vectors == 13'd5760) && (st_phase == ST_READ);
    wire commit_owner_mismatch = (cmd_epoch != owner_epoch_q) || (cmd_frame != owner_frame_q);

    reg [2:0] command_error;
    always @* begin
        command_error = ERR_NONE;
        case (cmd_op)
            OP_BEGIN: begin
                if (active) command_error = ERR_BEGIN_ACTIVE;
                else if (begin_identity_hit) command_error = ERR_BEGIN_IDENTITY;
            end
            OP_COMMIT: begin
                if (!active) command_error = ERR_NO_OWNER;
                else if (commit_owner_mismatch) command_error = ERR_OWNER;
                else if (!commit_complete) command_error = ERR_INCOMPLETE;
            end
            default: command_error = ERR_NONE;
        endcase
    end

    wire read_base   = private_run && active && !all_written && (st_phase == ST_READ);
    wire update_base = private_run && active && (st_phase == ST_UPDATE);
    wire reply_base  = private_run && active && (st_phase == ST_REPLY);

    wire [11:0] held_tail = (held_group == 3'd5) ? 12'h00F : 12'hFFF;
    wire read_range_bad  = (req_group > 3'd5) || (req_pixel > 10'd959);
    wire read_idx_ne     = ({req_group, req_pixel} != {sequence_group, sequence_pixel});
    wire read_index_bad  = read_range_bad || read_idx_ne;
    wire update_tag_ne   = (update_tag != held_tag);
    wire update_error_bad = |(update_error & held_tail);
    wire update_payload_bad = update_tag_ne || update_error_bad;

    wire bad_read    = read_base && !cancel_fire_w && req_valid && read_index_bad;
    wire bad_update  = update_base && !cancel_fire_w && update_valid && update_payload_bad;
    wire bad_command = candidate_cmd_fire_w && (command_error != ERR_NONE);
    wire immediate_fault = bad_read || bad_update || bad_command;
    wire effective_kill = (GLOBAL_GUARD != 0) && (guard_failed || guard_kill || sticky_fault || immediate_fault);

    wire data_cmd_clear = !candidate_cmd_fire_w && !global_stop;
    wire read_fire   = read_base   && data_cmd_clear && req_valid    && !read_index_bad;
    wire update_fire = update_base && data_cmd_clear && update_valid && !update_payload_bad;
    wire old_fire    = reply_base  && data_cmd_clear && old_ready;

    wire begin_accept  = candidate_cmd_fire_w && (cmd_op == OP_BEGIN)  && !active && !global_stop && !begin_identity_hit;
    wire commit_accept = candidate_cmd_fire_w && (cmd_op == OP_COMMIT) && active && commit_complete && !global_stop && !commit_owner_mismatch;

    assign cmd_ready              = candidate_cmd_ready_w && !global_stop && ((GLOBAL_GUARD == 0) || !immediate_fault);
    assign cmd_reply_valid        = rst_n && control_valid && !effective_kill;
    assign cmd_reply_op           = control_op;
    assign cmd_reply_tag          = control_tag;
    assign cmd_reply_error        = control_error;
    assign cmd_reply_warm         = control_warm;

    assign candidate_req_ready    = read_base && !cancel_fire_w;
    assign candidate_old_valid    = reply_base && !cancel_fire_w;
    assign candidate_update_ready = update_base && !cancel_fire_w;

    assign req_ready              = read_base   && data_cmd_clear && !(req_valid    && read_index_bad);
    assign update_ready           = update_base && data_cmd_clear && !(update_valid && update_payload_bad);
    wire [191:0] cache_rd_word_w = {cache_hi_rdata_q, cache_rdata_q};
    assign old_valid              = reply_base  && data_cmd_clear;
    assign old_state              = (rst_n && warm_snapshot) ? cache_rd_word_w : 192'd0;
    assign old_group              = held_group;
    assign old_pixel              = held_pixel;
    assign old_tag                = held_tag;
    assign old_tail_mask          = held_tail;
    assign old_state_valid        = warm_snapshot;

    assign global_state_valid     = private_run && !immediate_fault && map_valid && !candidate_cmd_fire_w && !global_stop; // conservative
    assign transaction_active     = private_run && !immediate_fault && active && !cancel_fire_w && !global_stop;
    assign transaction_warm       = transaction_active && warm_snapshot;
    assign completed_vectors      = written_vectors;
    assign fault                  = rst_n && (sticky_fault || immediate_fault || global_stop);

    assign owner_active           = active;
    assign owner_epoch            = owner_epoch_q;
    assign owner_frame            = owner_frame_q;
    assign owner_phase            = (st_phase == ST_FLUSH) ? 2'd0 : st_phase[1:0];
    assign owner_completed        = written_vectors;

    assign ddr_rq_beats           = 8'd8;
    // st_phase resets to ST_READ (!= ST_FETCH), so omitting redundant combinational rst_n
    // breaks the cross-die dp_rst_rep[7] -> u_lif/rd_ready -> u_dm -> u_xing/u_trk path.
    assign ddr_rd_ready           = !sticky_fault && (st_phase == ST_FETCH) && !((GLOBAL_GUARD != 0) && (guard_failed || guard_kill));
    assign ddr_wq_data            = ddr_wq_valid ? {64'd0, cache_rd_word_w} : 256'd0;
    assign ddr_wq_mask            = 32'hFFFF_FFFF;
    assign ddr_wq_last            = (ddr_idx_q == 3'd7);
    assign ddr_busy               = (st_phase == ST_FETCH) || (st_phase == ST_FLUSH);
    assign ddr_dma_err            = ddr_dma_err_q;
    assign ddr_proto_err          = ddr_proto_err_q;

    wire cache_run_w    = rst_n && !effective_kill && !((GLOBAL_GUARD == 0) && immediate_fault)
                       && ((GLOBAL_GUARD != 0) || !sticky_fault) && !candidate_cmd_fire_w && active;
    wire cache_fetch_ok = cache_run_w && (st_phase == ST_FETCH) && ddr_rd_valid && ddr_rd_ready
                       && !ddr_rd_error && (ddr_rd_last == (ddr_idx_q == 3'd7));
    wire cache_upd_ok   = cache_run_w && (st_phase == ST_UPDATE) && update_fire;
    wire cache_we_w     = cache_fetch_ok || cache_upd_ok;
    wire [2:0] cache_waddr_w   = (st_phase == ST_FETCH) ? ddr_idx_q : held_pixel[2:0];
    wire [191:0] cache_raw_w   = (st_phase == ST_FETCH) ? ddr_rd_data[191:0] : update_state;
    wire [191:0] cache_wdata_w = (held_group == 3'd5) ? {128'd0, cache_raw_w[63:0]} : cache_raw_w;

    wire cache_rd_hit   = cache_run_w && (st_phase == ST_READ) && read_fire && warm_snapshot && (req_pixel[2:0] != 3'd0);
    wire cache_fetch_r0 = cache_fetch_ok && (ddr_idx_q == 3'd7);
    wire cache_upd_r0   = cache_upd_ok && (held_pixel[2:0] == 3'd7);
    wire cache_fl_next  = cache_run_w && (st_phase == ST_FLUSH) && ddr_wq_valid && ddr_wq_ready && (ddr_idx_q != 3'd7);
    wire cache_re_w     = cache_rd_hit || cache_fetch_r0 || cache_upd_r0 || cache_fl_next;
    wire [2:0] cache_raddr_w = cache_rd_hit  ? req_pixel[2:0] :
                               cache_fl_next ? (ddr_idx_q + 3'd1) : 3'd0;

    always @(posedge clk) begin
        if (cache_we_w) begin
            cache_vec_mem[cache_waddr_w] <= cache_wdata_w[127:0];
            cache_hi_mem[cache_waddr_w]  <= cache_wdata_w[191:128];
        end
    end
    always @(posedge clk) begin
        if (cache_re_w) begin
            cache_rdata_q    <= cache_vec_mem[cache_raddr_w];
            cache_hi_rdata_q <= cache_hi_mem[cache_raddr_w];
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            sticky_fault            <= 1'b0;
            ddr_dma_err_q           <= 1'b0;
            ddr_proto_err_q         <= 1'b0;
            active                  <= 1'b0;
            warm_snapshot           <= 1'b0;
            map_valid               <= 1'b0;
            st_phase                <= ST_READ;
            owner_epoch_q           <= 32'd0;
            owner_frame_q           <= 64'd0;
            begun_valid             <= 1'b0;
            begun_epoch             <= 32'd0;
            begun_frame             <= 64'd0;
            committed_epoch         <= 32'd0;
            committed_frame_next    <= 64'd0;
            committed_frame_not_max <= 1'b0;
            sequence_group          <= 3'd0;
            sequence_pixel          <= 10'd0;
            written_vectors         <= 13'd0;
            all_written             <= 1'b0;
            control_valid           <= 1'b0;
            control_op              <= 2'd0;
            control_tag             <= 32'd0;
            control_error           <= 3'd0;
            control_warm            <= 1'b0;
            held_group              <= 3'd0;
            held_pixel              <= 10'd0;
            held_tag                <= 32'd0;
            ddr_rq_valid            <= 1'b0;
            ddr_rq_addr             <= 32'd0;
            ddr_wq_valid            <= 1'b0;
            ddr_wq_addr             <= 32'd0;
            ddr_idx_q               <= 3'd0;
            flush_wait_done_q       <= 1'b0;
        end else begin
            if (!effective_kill) begin
                if (control_valid && cmd_reply_ready)
                    control_valid <= 1'b0;
                if (candidate_cmd_fire_w) begin
                    control_valid <= 1'b1;
                    control_op    <= cmd_op;
                    control_tag   <= cmd_tag;
                    control_error <= command_error;
                    if (cmd_op == OP_BEGIN)
                        control_warm <= !active && !begin_identity_hit && begin_warm;
                    else if (cmd_op == OP_COMMIT)
                        control_warm <= active && warm_snapshot;
                    else
                        control_warm <= 1'b0;
                end
            end

            if (begin_accept) begin
                begun_valid   <= 1'b1;
                owner_epoch_q <= cmd_epoch;
                owner_frame_q <= cmd_frame;
                begun_epoch   <= cmd_epoch;
                begun_frame   <= cmd_frame;
            end
            if (commit_accept) begin
                committed_epoch         <= owner_epoch_q;
                committed_frame_next    <= owner_frame_q + 64'd1;
                committed_frame_not_max <= (owner_frame_q != 64'hFFFFFFFF_FFFFFFFF);
            end

            if (effective_kill) begin
                map_valid    <= 1'b0;
                ddr_rq_valid <= 1'b0;
                ddr_wq_valid <= 1'b0;
                if (!guard_failed && !sticky_fault && immediate_fault)
                    sticky_fault <= 1'b1;
            end else if ((GLOBAL_GUARD == 0) && immediate_fault) begin
                sticky_fault    <= 1'b1;
                map_valid       <= 1'b0;
                active          <= 1'b0;
                warm_snapshot   <= 1'b0;
                st_phase        <= ST_READ;
                sequence_group  <= 3'd0;
                sequence_pixel  <= 10'd0;
                written_vectors <= 13'd0;
                all_written     <= 1'b0;
                ddr_rq_valid    <= 1'b0;
                ddr_wq_valid    <= 1'b0;
            end else if ((GLOBAL_GUARD != 0) || !sticky_fault) begin
                if (candidate_cmd_fire_w) begin
                    case (cmd_op)
                        OP_BEGIN: begin
                            active          <= 1'b1;
                            warm_snapshot   <= begin_warm;
                            map_valid       <= 1'b0;
                            st_phase        <= ST_READ;
                            sequence_group  <= 3'd0;
                            sequence_pixel  <= 10'd0;
                            written_vectors <= 13'd0;
                            all_written     <= 1'b0;
                            ddr_rq_valid    <= 1'b0;
                            ddr_wq_valid    <= 1'b0;
                        end
                        OP_COMMIT: begin
                            map_valid     <= 1'b1;
                            active        <= 1'b0;
                            warm_snapshot <= 1'b0;
                            st_phase      <= ST_READ;
                        end
                        OP_ABORT, OP_INVALIDATE: begin
                            map_valid       <= 1'b0;
                            active          <= 1'b0;
                            warm_snapshot   <= 1'b0;
                            st_phase        <= ST_READ;
                            sequence_group  <= 3'd0;
                            sequence_pixel  <= 10'd0;
                            written_vectors <= 13'd0;
                            all_written     <= 1'b0;
                            ddr_rq_valid    <= 1'b0;
                            ddr_wq_valid    <= 1'b0;
                        end
                        default: begin end
                    endcase
                end else if (active) begin
                    case (st_phase)
                        ST_READ: begin
                            if (read_fire) begin
                                held_group <= req_group;
                                held_pixel <= req_pixel;
                                held_tag   <= req_tag;
                                if (warm_snapshot && (req_pixel[2:0] == 3'd0)) begin
                                    ddr_rq_valid <= 1'b1;
                                    ddr_rq_addr  <= LIF_SHADOW_BASE | {14'd0, req_group, req_pixel[9:3], 8'd0};
                                    ddr_idx_q    <= 3'd0;
                                    st_phase     <= ST_FETCH;
                                end else begin
                                    st_phase    <= ST_REPLY;
                                end
                            end
                        end

                        ST_FETCH: begin
                            if (ddr_rq_valid && ddr_rq_ready)
                                ddr_rq_valid <= 1'b0;
                            if (ddr_rd_valid && ddr_rd_ready) begin
                                if (ddr_rd_error) begin
                                    sticky_fault  <= 1'b1;
                                    ddr_dma_err_q <= 1'b1;
                                    map_valid     <= 1'b0;
                                end else if (ddr_rd_last != (ddr_idx_q == 3'd7)) begin
                                    sticky_fault    <= 1'b1;
                                    ddr_proto_err_q <= 1'b1;
                                    map_valid       <= 1'b0;
                                end else begin
                                    if (ddr_idx_q == 3'd7)
                                        st_phase <= ST_REPLY;
                                    else
                                        ddr_idx_q <= ddr_idx_q + 3'd1;
                                end
                            end
                        end

                        ST_REPLY: begin
                            if (old_fire)
                                st_phase <= ST_UPDATE;
                        end

                        ST_UPDATE: begin
                            if (update_fire) begin
                                written_vectors <= written_vectors + 13'd1;
                                if (sequence_pixel == 10'd959) begin
                                    if (sequence_group == 3'd5) begin
                                        all_written <= 1'b1;
                                    end else begin
                                        sequence_pixel <= 10'd0;
                                        sequence_group <= sequence_group + 3'd1;
                                    end
                                end else begin
                                    sequence_pixel <= sequence_pixel + 10'd1;
                                end
                                if (held_pixel[2:0] == 3'd7) begin
                                    ddr_idx_q         <= 3'd0;
                                    ddr_wq_valid      <= 1'b1;
                                    ddr_wq_addr       <= LIF_SHADOW_BASE | {14'd0, held_group, held_pixel[9:3], 8'd0};
                                    flush_wait_done_q <= 1'b0;
                                    st_phase          <= ST_FLUSH;
                                end else begin
                                    st_phase <= ST_READ;
                                end
                            end
                        end

                        ST_FLUSH: begin
                            if (ddr_wq_valid && ddr_wq_ready) begin
                                ddr_wq_addr <= ddr_wq_addr + 32'd32;
                                if (ddr_idx_q == 3'd7) begin
                                    ddr_wq_valid      <= 1'b0;
                                    flush_wait_done_q <= 1'b1;
                                end else begin
                                    ddr_idx_q <= ddr_idx_q + 3'd1;
                                end
                            end
                            if (ddr_wr_err && (flush_wait_done_q || ddr_wq_valid)) begin
                                sticky_fault      <= 1'b1;
                                ddr_dma_err_q     <= 1'b1;
                                map_valid         <= 1'b0;
                                ddr_wq_valid      <= 1'b0;
                                flush_wait_done_q <= 1'b0;
                            end else if (ddr_wr_done && (flush_wait_done_q || (ddr_wq_valid && ddr_wq_ready && (ddr_idx_q == 3'd7)))) begin
                                flush_wait_done_q <= 1'b0;
                                st_phase          <= ST_READ;
                            end
                        end

                        default: st_phase <= ST_READ;
                    endcase
                end
            end
        end
    end
endmodule
