// P10 streaming 2-word-window variant of eits_dw_row_formatter (C4 area cut).
// Replaces the 12 x 3 x 17 x 16 = 9,792-FF row cache and 36 x 17:1 muxes with a
// tiny 2-word (32-bit) sliding window per row per lane streamed directly from the
// 64-DPB eits_source_pool (even/odd parity dual-port simultaneous read).
// Single clock, mandatory synchronous active-low reset, binary inputs only.
module eits_p10_dw_row_formatter_c3 (
    input wire clk,
    input wire rst_n,
    input wire [1:0] pool_mode_known,
    input wire [1:0] pool_mode_load,
    input wire [63:0] load_a_ce,
    input wire [639:0] load_a_row,
    input wire [127:0] load_a_byte_enable,
    input wire [1023:0] load_a_write_data,
    input wire cmd_valid,
    output wire cmd_ready,
    input wire cmd_pool,
    input wire [3:0] cmd_oh,
    input wire [4:0] cmd_ow,
    input wire cmd_stride_h2,
    input wire cmd_stride_w2,
    input wire [11:0] cmd_tail_valid,
    input wire [31:0] cmd_base_tag,
    output wire rsp_valid,
    input wire rsp_ready,
    output wire [1535:0] rsp_activation,
    output wire rsp_pool,
    output wire [3:0] rsp_pixel_y,
    output wire [4:0] rsp_pixel_x,
    output wire [11:0] rsp_tail_valid,
    output wire [31:0] rsp_tag,
    output wire [1:0] pool_busy,
    output wire busy,
    output wire fault,
    output wire [1023:0] raw_native_a_read_data,
    output wire [1023:0] raw_native_b_read_data
);
    wire [1:0] effective_mode_known;
    wire [1:0] effective_mode_load;
    wire [63:0] native_a_ce;
    wire [639:0] native_a_row;
    wire [127:0] native_a_byte_enable;
    wire [1023:0] native_a_write_data;
    wire [63:0] native_b_ce;
    wire [639:0] native_b_row;
    eits_p10_dw_row_formatter_core_c3 u_formatter (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable), .load_a_write_data(load_a_write_data),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_pool(cmd_pool),
        .cmd_oh(cmd_oh), .cmd_ow(cmd_ow),
        .cmd_stride_h2(cmd_stride_h2), .cmd_stride_w2(cmd_stride_w2),
        .cmd_tail_valid(cmd_tail_valid), .cmd_base_tag(cmd_base_tag),
        .rsp_valid(rsp_valid), .rsp_ready(rsp_ready), .rsp_activation(rsp_activation),
        .rsp_pool(rsp_pool), .rsp_pixel_y(rsp_pixel_y), .rsp_pixel_x(rsp_pixel_x),
        .rsp_tail_valid(rsp_tail_valid), .rsp_tag(rsp_tag),
        .pool_busy(pool_busy), .busy(busy), .fault(fault),
        .effective_mode_known(effective_mode_known), .effective_mode_load(effective_mode_load),
        .native_a_ce(native_a_ce), .native_a_row(native_a_row),
        .native_a_byte_enable(native_a_byte_enable), .native_a_write_data(native_a_write_data),
        .native_a_read_data(raw_native_a_read_data),
        .native_b_ce(native_b_ce), .native_b_row(native_b_row),
        .native_b_read_data(raw_native_b_read_data),
        .thin_a_row_even(), .thin_a_row_odd(), .thin_b_row(),
        .fault_state_only(), .rsp_valid_raw(), .busy_raw()
    );
    eits_source_pool u_source_pool (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(effective_mode_known), .pool_mode_load(effective_mode_load),
        .port_a_ce(native_a_ce), .port_a_row(native_a_row),
        .port_a_byte_enable(native_a_byte_enable), .port_a_write_data(native_a_write_data),
        .port_a_read_data(raw_native_a_read_data),
        .port_b_ce(native_b_ce), .port_b_row(native_b_row),
        .port_b_read_data(raw_native_b_read_data)
    );
endmodule

/* verilator lint_off DECLFILENAME */
module eits_p10_dw_row_formatter_core_c3 #(
    parameter TRUSTED_CAPTURED_COMMAND = 1'b0,
    parameter OMIT_ROW_BUSES = 1'b0,
    parameter POOL_PREMUXED = 1'b0
) (
    input wire clk,
    input wire rst_n,
    input wire [1:0] pool_mode_known,
    input wire [1:0] pool_mode_load,
    input wire [63:0] load_a_ce,
    input wire [639:0] load_a_row,
    input wire [127:0] load_a_byte_enable,
    input wire [1023:0] load_a_write_data,

    input wire cmd_valid,
    output wire cmd_ready,
    input wire cmd_pool,
    input wire [3:0] cmd_oh,
    input wire [4:0] cmd_ow,
    input wire cmd_stride_h2,
    input wire cmd_stride_w2,
    input wire [11:0] cmd_tail_valid,
    input wire [31:0] cmd_base_tag,

    output wire rsp_valid,
    input wire rsp_ready,
    output wire [1535:0] rsp_activation,
    output wire rsp_pool,
    output wire [3:0] rsp_pixel_y,
    output wire [4:0] rsp_pixel_x,
    output wire [11:0] rsp_tail_valid,
    output wire [31:0] rsp_tag,
    output wire [1:0] pool_busy,
    output wire busy,
    output wire fault,

    output wire [1:0] effective_mode_known,
    output wire [1:0] effective_mode_load,
    output wire [63:0] native_a_ce,
    output wire [639:0] native_a_row,
    output wire [127:0] native_a_byte_enable,
    output wire [1023:0] native_a_write_data,
    input wire [1023:0] native_a_read_data,
    output wire [63:0] native_b_ce,
    output wire [639:0] native_b_row,
    input wire [1023:0] native_b_read_data,
    output wire [9:0] thin_a_row_even,
    output wire [9:0] thin_a_row_odd,
    output wire [9:0] thin_b_row,
    output wire fault_state_only,
    output wire rsp_valid_raw,
    output wire busy_raw
);
/* verilator lint_on DECLFILENAME */
    /* verilator lint_off UNUSEDSIGNAL */
    wire [255:0] unused_native_a_units_24_to_31 =
        {native_a_read_data[1023:896], native_a_read_data[511:384]};
    wire [255:0] unused_native_b_units_24_to_31 =
        {native_b_read_data[1023:896], native_b_read_data[511:384]};
    /* verilator lint_on UNUSEDSIGNAL */

    localparam [2:0] ST_IDLE    = 3'd0;
    localparam [2:0] ST_RD0     = 3'd1;
    localparam [2:0] ST_RD1     = 3'd2;
    localparam [2:0] ST_RD_NEXT = 3'd3;
    localparam [2:0] ST_CAP     = 3'd4;
    localparam [2:0] ST_FILL    = 3'd5;
    localparam [2:0] ST_ISSUE   = 3'd6;

    reg [2:0] state_q;
    reg active_q;
    (* syn_preserve = 1 *) reg [5:0] active_g_q;
    (* syn_preserve = 1 *) reg [5:0] pend_v_g_q;
    (* syn_preserve = 1 *) reg [5:0] pend_hi_g_q;
    reg fault_q;
    reg pool_q;
    reg [3:0] oh_q;
    reg [4:0] ow_q;
    reg sh2_q;
    reg sw2_q;
    reg [4:0] words_q;
    reg [11:0] tail_q;
    reg [3:0] pixel_y_q;
    reg [4:0] pixel_x_q;
    reg [31:0] tag_q;
    reg vector_valid_q;

    reg [4:0] cur_w_q;
    reg top_parity_q;
    reg [9:0] top_base_q;
    reg [9:0] mid_base_q;
    reg [9:0] bot_base_q;

    reg pending_valid_q;
    reg pending_pool_q;
    reg pending_parity_q;
    (* syn_preserve = 1 *) reg [2:0] pend_par_rep_q;
    reg pending_hi_q;

    wire [1:0] mode_compute;
    wire [1:0] mode_load;
    assign mode_compute[0] = (pool_mode_known[0] === 1'b1) && (pool_mode_load[0] === 1'b0);
    assign mode_compute[1] = (pool_mode_known[1] === 1'b1) && (pool_mode_load[1] === 1'b0);
    assign mode_load[0] = (pool_mode_known[0] === 1'b1) && (pool_mode_load[0] === 1'b1);
    assign mode_load[1] = (pool_mode_known[1] === 1'b1) && (pool_mode_load[1] === 1'b1);

    wire [3:0] cmd_oh_minus_one = cmd_oh - 4'd1;
    wire [4:0] cmd_ow_minus_one = cmd_ow - 5'd1;
    wire [5:0] cmd_patch_h = (cmd_stride_h2
        ? {1'b0, cmd_oh_minus_one, 1'b0} : {2'b0, cmd_oh_minus_one}) + 6'd3;
    wire [6:0] cmd_patch_w = (cmd_stride_w2
        ? {1'b0, cmd_ow_minus_one, 1'b0} : {2'b0, cmd_ow_minus_one}) + 7'd3;
    wire [5:0] cmd_words = cmd_patch_w[6:1] + {5'b0, cmd_patch_w[0]};
    wire [8:0] cmd_pixels =
        (cmd_oh[0] ? {4'b0, cmd_ow} : 9'd0)
        + (cmd_oh[1] ? {3'b0, cmd_ow, 1'b0} : 9'd0)
        + (cmd_oh[2] ? {2'b0, cmd_ow, 2'b0} : 9'd0)
        + (cmd_oh[3] ? {1'b0, cmd_ow, 3'b0} : 9'd0);
    wire [7:0] cmd_tag_room = 8'd128 - cmd_pixels[7:0];
    /* verilator lint_off UNUSEDSIGNAL */
    wire unused_cmd_pixels_high = cmd_pixels[8];
    /* verilator lint_on UNUSEDSIGNAL */
    wire command_tag_valid = !(&cmd_base_tag[31:7])
        || ({1'b0, cmd_base_tag[6:0]} <= cmd_tag_room);
    wire command_geometry_valid = (cmd_oh >= 4'd1) && (cmd_oh <= 4'd8)
        && (cmd_ow >= 5'd1) && (cmd_ow <= 5'd16)
        && (cmd_patch_h <= 6'd17) && (cmd_patch_w <= 7'd33)
        && (cmd_words <= 6'd17) && command_tag_valid;
    wire selected_compute = cmd_pool ? mode_compute[1] : mode_compute[0];
    assign pool_busy = active_q ? (pool_q ? 2'b10 : 2'b01) : 2'b00;
    wire busy_mode_fault = (pool_busy[0] && !mode_compute[0])
        || (pool_busy[1] && !mode_compute[1]);
    wire command_fault = (cmd_valid === 1'b1)
        && ((!TRUSTED_CAPTURED_COMMAND && !command_geometry_valid) || !selected_compute);
    wire fault_now = (rst_n === 1'b1) && (busy_mode_fault || command_fault);
    assign fault = fault_q || fault_now;
    assign fault_state_only = fault_q || ((rst_n === 1'b1) && busy_mode_fault);
    assign rsp_valid_raw = vector_valid_q;
    assign busy_raw = active_q;
    wire run_allowed = (rst_n === 1'b1) && (fault === 1'b0);
    assign busy = active_q || fault;
    assign cmd_ready = run_allowed && !active_q;
    wire command_accept = cmd_ready && (cmd_valid === 1'b1);

    wire [1535:0] packed_out;
    assign rsp_valid = run_allowed && vector_valid_q;
    assign rsp_activation = packed_out;
    assign rsp_pool = pool_q;
    assign rsp_pixel_y = pixel_y_q;
    assign rsp_pixel_x = pixel_x_q;
    assign rsp_tail_valid = tail_q;
    assign rsp_tag = tag_q;
    wire response_accept = rsp_valid && (rsp_ready === 1'b1);
    wire [5:0] next_x = {1'b0, pixel_x_q} + 6'd1;
    wire [4:0] next_y = {1'b0, pixel_y_q} + 5'd1;
    reg        more_columns_q;
    wire more_columns = more_columns_q;
    wire more_rows = next_y < {1'b0, oh_q};
    wire advance_word = sw2_q || pixel_x_q[0];

    assign effective_mode_known = pool_busy | mode_compute | mode_load;
    assign effective_mode_load = (~pool_busy) & mode_load;
    wire [1:0] loader_allowed = {2{run_allowed}} & (~pool_busy) & mode_load;

    // Native reads come exclusively from registered state (or command_accept)
    // so external rsp_ready never feeds DPB CE/address paths.
    wire state_read = (state_q == ST_RD0) || (state_q == ST_RD1) || (state_q == ST_RD_NEXT);
    wire read_issue = command_accept || (run_allowed && active_q && state_read);

    wire plan_pool = command_accept ? cmd_pool : pool_q;
    wire [11:0] plan_tail = command_accept ? cmd_tail_valid : tail_q;
    wire plan_top_par = (!active_q) ? 1'b0 : top_parity_q;
    // Compute active 10-bit row addresses purely from local state registers, then select
    // start constants when !active_q (command_accept implies !active_q; when idle CE=0)
    // so u_tc/P -> command_accept never reaches the BSRAM address pins.
    wire [4:0] active_plan_w = (state_q == ST_RD0) ? 5'd0
        : ((state_q == ST_RD1) ? 5'd1 : (cur_w_q + 5'd1));
    wire plan_hi = !command_accept && ((state_q == ST_RD1) || (state_q == ST_RD_NEXT));

    wire [9:0] active_top_row = top_base_q + {5'b0, active_plan_w};
    wire [9:0] active_mid_row = mid_base_q + {5'b0, active_plan_w};
    wire [9:0] active_bot_row = bot_base_q + {5'b0, active_plan_w};
    wire [9:0] plan_top_row = (!active_q) ? 10'd0 : active_top_row;
    wire [9:0] plan_mid_row = (!active_q) ? 10'd0 : active_mid_row;
    wire [9:0] plan_bot_row = (!active_q) ? {5'b0, cmd_words[4:0]} : active_bot_row;
    assign thin_a_row_even = plan_top_par ? plan_mid_row : plan_top_row;
    assign thin_a_row_odd  = plan_top_par ? plan_top_row : plan_mid_row;
    assign thin_b_row      = plan_bot_row;

    genvar p;
    genvar u;
    generate
        for (p=0; p<2; p=p+1) begin : g_native_pool
            for (u=0; u<32; u=u+1) begin : g_native_unit
                localparam integer INDEX = p*32 + u;
                wire loader_plan = mode_load[p] && !pool_busy[p];
                if (u < 24) begin : g_dw_unit
                    localparam integer LANE = u/2;
                    localparam integer UNIT_PAR = u%2;
                    wire is_top_unit = (plan_top_par == UNIT_PAR[0]);
                    wire active_lane = read_issue && (plan_pool == p[0]) && plan_tail[LANE];
                    wire read_a = active_lane;
                    wire read_b = active_lane && is_top_unit;
                    assign native_a_ce[INDEX] = read_a || (loader_allowed[p] && load_a_ce[INDEX]);
                    assign native_a_row[INDEX*10 +: 10] = OMIT_ROW_BUSES ? 10'b0
                        : (loader_plan ? load_a_row[INDEX*10 +: 10] : (is_top_unit ? plan_top_row : plan_mid_row));
                    assign native_b_ce[INDEX] = read_b;
                    assign native_b_row[INDEX*10 +: 10] = OMIT_ROW_BUSES ? 10'b0
                        : (is_top_unit ? plan_bot_row : 10'd0);
                end else begin : g_other_unit
                    assign native_a_ce[INDEX] = loader_allowed[p] && load_a_ce[INDEX];
                    assign native_a_row[INDEX*10 +: 10] = OMIT_ROW_BUSES ? 10'b0
                        : (loader_plan ? load_a_row[INDEX*10 +: 10] : 10'b0);
                    assign native_b_ce[INDEX] = 1'b0;
                    assign native_b_row[INDEX*10 +: 10] = 10'b0;
                end
                assign native_a_byte_enable[INDEX*2 +: 2] = loader_allowed[p]
                    ? load_a_byte_enable[INDEX*2 +: 2] : 2'b00;
                assign native_a_write_data[INDEX*16 +: 16] = loader_allowed[p]
                    ? load_a_write_data[INDEX*16 +: 16] : 16'b0;
            end
        end
    endgenerate

    // Unified 1-byte shift: stride-1 shifts once on ST_ISSUE accept (both even->odd and odd->next_word);
    // stride-2 shifts once on ST_ISSUE accept and once more on ST_RD_NEXT (before ST_CAP reloads hi_q).
    // Folding tail_q into capture makes rsp_activation a direct flop output (zero output mux).
    // State-only run gate for active lane datapaths: while active_q=1 (or pend_v_q=1),
    // cmd_ready=0 so command_accept=0; gating lanes on fault_state_only removes the
    // external cmd_valid -> command_fault -> fault_now cone from 1,000+ lane FFs.
    (* syn_keep = 1 *) wire dw_lane_run_k = (rst_n === 1'b1) && !fault_state_only;
    wire shf_step1_w = (state_q == ST_ISSUE) && vector_valid_q && (rsp_ready === 1'b1) && more_columns;
    wire shf_step2_w = (state_q == ST_RD_NEXT) && sw2_q;
    wire shf_1byte_w = shf_step1_w || shf_step2_w;
    (* syn_keep = 1 *) wire [5:0] shf_1byte_g;
    genvar shg;
    generate
        for (shg = 0; shg < 6; shg = shg + 1) begin : g_shf_rep
            assign shf_1byte_g[shg] = dw_lane_run_k && active_g_q[shg] && shf_1byte_w;
        end
    endgenerate

    genvar lane;
    generate
        for (lane=0; lane<12; lane=lane+1) begin : g_lane
            wire cap_ret_l   = dw_lane_run_k && pend_v_g_q[lane / 2];
            wire shf_1byte_l = shf_1byte_g[lane / 2];
            wire pend_hi_l   = pend_hi_g_q[lane / 2];
            wire [15:0] ev_a = (!POOL_PREMUXED && pending_pool_q)
                ? native_a_read_data[(32+lane*2)*16 +: 16] : native_a_read_data[(lane*2)*16 +: 16];
            wire [15:0] ev_b = (!POOL_PREMUXED && pending_pool_q)
                ? native_b_read_data[(32+lane*2)*16 +: 16] : native_b_read_data[(lane*2)*16 +: 16];
            wire [15:0] od_a = (!POOL_PREMUXED && pending_pool_q)
                ? native_a_read_data[(33+lane*2)*16 +: 16] : native_a_read_data[(1+lane*2)*16 +: 16];
            wire [15:0] od_b = (!POOL_PREMUXED && pending_pool_q)
                ? native_b_read_data[(33+lane*2)*16 +: 16] : native_b_read_data[(1+lane*2)*16 +: 16];

            wire pend_par_l = (lane < 3) ? pending_parity_q : pend_par_rep_q[(lane - 3) / 3];
            wire [15:0] top_ret = tail_q[lane] ? (pend_par_l ? od_a : ev_a) : 16'd0;
            wire [15:0] bot_ret = tail_q[lane] ? (pend_par_l ? od_b : ev_b) : 16'd0;
            wire [15:0] mid_ret = tail_q[lane] ? (pend_par_l ? ev_a : od_a) : 16'd0;

            reg [15:0] top_lo_q, top_hi_q;
            reg [15:0] mid_lo_q, mid_hi_q;
            reg [15:0] bot_lo_q, bot_hi_q;

            always @(posedge clk) begin
                if (shf_1byte_l) begin
                    top_lo_q      <= {top_hi_q[7:0], top_lo_q[15:8]};
                    mid_lo_q      <= {mid_hi_q[7:0], mid_lo_q[15:8]};
                    bot_lo_q      <= {bot_hi_q[7:0], bot_lo_q[15:8]};
                    top_hi_q[7:0] <= top_hi_q[15:8];
                    mid_hi_q[7:0] <= mid_hi_q[15:8];
                    bot_hi_q[7:0] <= bot_hi_q[15:8];
                end else if (cap_ret_l && !pend_hi_l) begin
                    top_lo_q <= top_ret;
                    mid_lo_q <= mid_ret;
                    bot_lo_q <= bot_ret;
                end else if (cap_ret_l && pend_hi_l) begin
                    top_hi_q[7:0] <= top_ret[7:0];
                    mid_hi_q[7:0] <= mid_ret[7:0];
                    bot_hi_q[7:0] <= bot_ret[7:0];
                end
                if (cap_ret_l && pend_hi_l) begin
                    top_hi_q[15:8] <= top_ret[15:8];
                    mid_hi_q[15:8] <= mid_ret[15:8];
                    bot_hi_q[15:8] <= bot_ret[15:8];
                end
            end

            assign packed_out[lane*128 +: 128] = {56'b0,
                bot_hi_q[7:0], bot_lo_q,
                mid_hi_q[7:0], mid_lo_q,
                top_hi_q[7:0], top_lo_q};
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n) begin
            state_q <= ST_IDLE;
            active_q <= 1'b0;
            fault_q <= 1'b0;
            vector_valid_q <= 1'b0;
            pending_valid_q <= 1'b0;
            active_g_q <= 6'd0;
            pend_v_g_q <= 6'd0;
            pend_hi_g_q <= 6'd0;
            more_columns_q <= 1'b0;
        end else if (fault_now) begin
            fault_q <= 1'b1;
        end else if (!fault_q) begin
            pending_valid_q <= read_issue;
            pend_v_g_q <= {6{read_issue}};
            if (read_issue) begin
                pending_pool_q <= plan_pool;
                pending_parity_q <= plan_top_par;
                pend_par_rep_q <= {3{plan_top_par}};
                pending_hi_q <= plan_hi;
                pend_hi_g_q <= {6{plan_hi}};
            end
            if (command_accept) begin
                active_q <= 1'b1;
                active_g_q <= 6'b111111;
                pool_q <= cmd_pool;
                oh_q <= cmd_oh;
                ow_q <= cmd_ow;
                sh2_q <= cmd_stride_h2;
                sw2_q <= cmd_stride_w2;
                words_q <= cmd_words[4:0];
                tail_q <= cmd_tail_valid;
                pixel_y_q <= 4'd0;
                pixel_x_q <= 5'd0;
                more_columns_q <= (cmd_ow > 5'd1);
                tag_q <= cmd_base_tag;
                vector_valid_q <= 1'b0;
                cur_w_q <= 5'd0;
                top_parity_q <= 1'b0;
                top_base_q <= 10'd0;
                mid_base_q <= 10'd0;
                bot_base_q <= {5'b0, cmd_words[4:0]};
                state_q <= ST_RD1;
            end else begin
                case (state_q)
                    ST_RD0: begin
                        state_q <= ST_RD1;
                    end
                    ST_RD1: begin
                        state_q <= ST_CAP;
                    end
                    ST_RD_NEXT: begin
                        state_q <= ST_CAP;
                    end
                    ST_CAP: begin
                        state_q <= ST_FILL;
                    end
                    ST_FILL: begin
                        vector_valid_q <= 1'b1;
                        state_q <= ST_ISSUE;
                    end
                    ST_ISSUE: begin
                        if (response_accept) begin
                            if (more_columns) begin
                                pixel_x_q <= next_x[4:0];
                                more_columns_q <= ({1'b0, next_x[4:0]} + 6'd1) < {1'b0, ow_q};
                                tag_q <= tag_q + 32'd1;
                                if (advance_word) begin
                                    cur_w_q <= cur_w_q + 5'd1;
                                    vector_valid_q <= 1'b0;
                                    state_q <= ST_RD_NEXT;
                                end
                            end else if (more_rows) begin
                                vector_valid_q <= 1'b0;
                                pixel_x_q <= 5'd0;
                                more_columns_q <= (ow_q > 5'd1);
                                pixel_y_q <= next_y[3:0];
                                tag_q <= tag_q + 32'd1;
                                cur_w_q <= 5'd0;
                                if (sh2_q) begin
                                    top_base_q <= bot_base_q;
                                    mid_base_q <= mid_base_q + {5'b0, words_q};
                                    bot_base_q <= bot_base_q + {5'b0, words_q};
                                end else begin
                                    top_base_q <= mid_base_q;
                                    mid_base_q <= bot_base_q;
                                    bot_base_q <= mid_base_q + {5'b0, words_q};
                                    top_parity_q <= !top_parity_q;
                                end
                                state_q <= ST_RD0;
                            end else begin
                                vector_valid_q <= 1'b0;
                                active_q <= 1'b0;
                                active_g_q <= 6'd0;
                                state_q <= ST_IDLE;
                            end
                        end
                    end
                    default: begin
                    end
                endcase
            end
        end
    end
endmodule
