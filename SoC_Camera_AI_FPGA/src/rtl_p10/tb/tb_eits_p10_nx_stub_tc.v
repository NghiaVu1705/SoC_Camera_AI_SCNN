`timescale 1ns/1ps
// tb_eits_p10_nx_stub_tc - behavioural stand-in of eits_conv_tile_controller for the node_exec TB.
//
// Sits behind the REAL eits_p10_conv_parent: accepts the command (conv_cmd_ready), consumes the DENSE plan
// stream (one record per cycle unless stalled) while checking EVERY plan record against the documented plan
// formula (index, source generation, tail mask, selector, pool words from exp_plane_words / exp_words_row =
// patched plane_words / words_row), waits the run time of the kind, writes one output-store record per pixel
// (W13 layout: identity, claim tag, pixel indices, lane mask, descriptor context / destination tags, data
// pattern) through the REAL eits_output_store write port and pulses done_valid for one cycle after the last
// write was accepted.  Run time: DENSE = plan stream (pixels * K cycles) + k_tail, other kinds k_other +
// pixels * K * k_pix (run-time inputs).  The write target is the node_exec output os_write_target (wiring rule W13).
// plan_bad / cmd_bad count mismatches; cmd_cnt counts accepted commands; last_cmd holds the last accepted one.
module tb_eits_p10_nx_stub_tc #(
    parameter [31:0]  SEED      = 32'hC0DE_0001
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          conv_cmd_valid,
    input  wire [3311:0] conv_cmd_record,
    output wire          conv_cmd_ready,
    input  wire          conv_plan_valid,
    input  wire [284:0]  conv_plan_record,
    output wire          conv_plan_ready,
    output wire          done_valid,
    input  wire [15:0]   k_tail,
    input  wire [15:0]   k_other,
    input  wire [15:0]   k_pix,
    input  wire [15:0]   k_stall,
    input  wire [15:0]   k_acc,
    input  wire [12:0]   exp_plane_words,
    input  wire [4:0]    exp_words_row,
    input  wire [1:0]    wr_target,
    output wire [63:0]   write_lease,
    output wire [63:0]   write_job,
    output wire [31:0]   write_bank_corr,
    output wire [31:0]   write_descriptor_tag,
    output wire          write_valid,
    output wire [31:0]   write_tag,
    output wire [7:0]    write_local_pixel,
    output wire [15:0]   write_global_pixel,
    output wire [1:0]    write_format,
    output wire [11:0]   write_lane_mask,
    output wire [31:0]   write_context_tag,
    output wire [31:0]   write_destination_tag,
    output wire [383:0]  write_value,
    output wire [11:0]   write_error,
    input  wire          write_ready,
    output wire          busy,
    output reg  [31:0]   cmd_cnt,
    output reg  [31:0]   plan_bad,
    output reg  [31:0]   plan_cnt,
    output reg  [3311:0] last_cmd
);
    function [7:0] pat8;
        input [15:0] ty;
        input [15:0] tx;
        input [8:0]  p;
        input [3:0]  l;
        input [3:0]  g;
        begin
            pat8 = ty[7:0] * 8'd7 + tx[7:0] * 8'd13 + p[7:0] * 8'd3 + {4'd0, l} * 8'd5 + {4'd0, g} * 8'd11 + 8'd1;
        end
    endfunction
    function [31:0] pat32;
        input [15:0] ty;
        input [15:0] tx;
        input [8:0]  p;
        input [3:0]  l;
        input [3:0]  g;
        begin
            pat32 = {pat8(ty, tx, p, l + 4'd3, g), pat8(ty, tx, p, l + 4'd2, g), pat8(ty, tx, p, l + 4'd1, g),
                     pat8(ty, tx, p, l, g)};
        end
    endfunction
    function [31:0] xs;
        input [31:0] s;
        reg   [31:0] t;
        begin
            t = s ^ (s << 13);
            t = t ^ (t >> 17);
            t = t ^ (t << 5);
            xs = t;
        end
    endfunction

    localparam [2:0] T_IDLE = 3'd0, T_ACC = 3'd1, T_PLAN = 3'd2, T_RUN = 3'd3, T_WR = 3'd4, T_DONE = 3'd5;
    reg [2:0]    st_q;
    reg [31:0]   rnd_q;
    reg [3311:0] cmd_q;
    reg [31:0]   tmr_q;
    reg          acc_q;
    reg          done_q;
    // decoded command
    wire [334:0] d_w     = cmd_q[2555:2221];
    wire [1:0]   kind_w  = cmd_q[1861:1860];
    wire [6:0]   kb_w    = cmd_q[1746:1740];
    wire         s1_w    = cmd_q[1898];
    wire [15:0]  lmask_w = cmd_q[1762:1747];
    wire [4:0]   tw_w    = d_w[188:184];
    wire [3:0]   th_w    = d_w[171:168];
    wire [8:0]   pix_w   = d_w[224:216];
    wire [15:0]  tx_w    = d_w[167:152];
    wire [15:0]  ty_w    = d_w[151:136];
    wire [15:0]  W_w     = d_w[135:120];
    wire [11:0]  mask_w  = d_w[238:227];
    wire [1:0]   fmt_w   = d_w[226:225];
    wire [3:0]   grp_w   = (d_w[103:88] >= 16'd12) ? (d_w[103:88] / 16'd12) : 4'd0;
    // plan checker state
    reg [3:0]    py_q, px_q;
    reg [6:0]    k_q;
    reg [9:0]    pidx_q;
    reg [10:0]   pcnt_q;
    reg [11:0]   pw_q;
    // write state
    reg [8:0]    wp_q;
    reg [3:0]    wx_q, wy_q;
    reg          wv_q;
    reg          plan_rdy_q;
    reg [1:0]    stall_q;
    integer      li;

    assign conv_cmd_ready = acc_q;
    assign conv_plan_ready = plan_rdy_q && (st_q == T_PLAN);
    assign done_valid = done_q;
    assign busy = (st_q != T_IDLE);

    // expected plan record of the current index
    wire [6:0]  kcur = k_q;
    wire        last_k = (k_q + 7'd1 == kb_w);
    wire [15:0] e_tail = last_k ? lmask_w : 16'hFFFF;
    wire        use_a = |e_tail[7:0];
    wire        use_b = |e_tail[15:8];
    wire [11:0] e_wa  = 12'd2 * {5'd0, kcur} * exp_plane_words[11:0] + pw_q;
    wire [11:0] e_wb  = e_wa + exp_plane_words[11:0];
    wire [3:0]  e_sel = s1_w ? px_q : {3'd0, px_q[0]};
    wire [284:0] e_rec = {e_tail, s1_w, e_sel, use_b ? e_wb[9:0] : 10'd0, use_a ? e_wa[9:0] : 10'd0,
                          use_b ? e_wb[11:10] : 2'd0, use_a ? e_wa[11:10] : 2'd0, 6'd0, pidx_q,
                          cmd_q[1575:1512], cmd_q[1827:1764], cmd_q[63:0], cmd_q[95:64]};
    wire [3:0]  pw_step_px = s1_w ? 4'd15 : 4'd1;
    wire        wordb = s1_w ? (px_q == 4'd15) : px_q[0];
    wire        lastpx = (px_q + 4'd1 == tw_w[3:0]) || (tw_w == 5'd16 && px_q == 4'd15);

    // write record
    wire [8:0]  wpix = wp_q;
    reg  [383:0] val;
    reg  [7:0]   b8;
    always @* begin
        val = 384'd0;
        for (li = 0; li < 12; li = li + 1) begin
            b8 = pat8(ty_w, tx_w, wp_q, li[3:0], grp_w);
            if (mask_w[li]) begin
                if (fmt_w == 2'd1) val[32 * li +: 32] = pat32(ty_w, tx_w, wp_q, li[3:0], grp_w);
                else               val[32 * li +: 32] = {{24{b8[7]}}, b8};
            end
        end
    end
    wire [31:0] gpix32 = ({16'd0, ty_w} + {28'd0, wy_q}) * {16'd0, W_w} + {16'd0, tx_w} + {28'd0, wx_q};
    assign write_valid = wv_q;
    assign write_lease = cmd_q[2156:2093];
    assign write_job = cmd_q[63:0];
    assign write_bank_corr = cmd_q[2220:2189];
    assign write_descriptor_tag = cmd_q[2188:2157];
    assign write_tag = {23'd0, wp_q};
    assign write_local_pixel = wp_q[7:0];
    assign write_global_pixel = gpix32[15:0];
    assign write_format = fmt_w;
    assign write_lane_mask = mask_w;
    assign write_context_tag = d_w[270:239];
    assign write_destination_tag = d_w[302:271];
    assign write_value = val;
    assign write_error = 12'd0;

    always @(posedge clk) begin
        if (!rst_n) begin
            st_q       <= T_IDLE;
            rnd_q      <= SEED;
            acc_q      <= 1'b0;
            done_q     <= 1'b0;
            wv_q       <= 1'b0;
            plan_rdy_q <= 1'b0;
            cmd_cnt    <= 32'd0;
            plan_bad   <= 32'd0;
            plan_cnt   <= 32'd0;
        end else begin
            rnd_q      <= xs(rnd_q);
            acc_q      <= 1'b0;
            done_q     <= 1'b0;
            plan_rdy_q <= (k_stall == 0) ? 1'b1 : ((rnd_q % 100) >= k_stall);
            case (st_q)
                T_IDLE: if (conv_cmd_valid) begin
                    tmr_q <= (k_acc > 0) ? (rnd_q % (k_acc + 1)) : 0;
                    st_q  <= T_ACC;
                end
                T_ACC: begin
                    if (tmr_q != 32'd0) tmr_q <= tmr_q - 32'd1;
                    else begin
                        acc_q    <= 1'b1;
                        cmd_q    <= conv_cmd_record;
                        last_cmd <= conv_cmd_record;
                        cmd_cnt  <= cmd_cnt + 32'd1;
                        py_q <= 4'd0; px_q <= 4'd0; k_q <= 7'd0; pidx_q <= 10'd0; pcnt_q <= 11'd0; pw_q <= 12'd0;
                        st_q <= T_PLAN;
                    end
                end
                T_PLAN: begin
                    // the parent drives conv_plan_valid for DENSE only; other kinds: wait the run time
                    if (conv_plan_valid && conv_plan_ready) begin
                        plan_cnt <= plan_cnt + 32'd1;
                        if (conv_plan_record !== e_rec) plan_bad <= plan_bad + 32'd1;
                        pidx_q <= pidx_q + 10'd1;
                        pcnt_q <= pcnt_q + 11'd1;
                        if (last_k) begin
                            k_q  <= 7'd0;
                            pw_q <= pw_q + {11'd0, (lastpx | wordb)};
                            if (lastpx) begin px_q <= 4'd0; py_q <= py_q + 4'd1; end
                            else px_q <= px_q + 4'd1;
                        end else begin
                            k_q <= k_q + 7'd1;
                        end
                    end
                    // plan complete: pixels * K records seen (DENSE) or the kind has no plan
                    if (kind_w == 2'd0) begin
                        if (pcnt_q == pix_w * kb_w[6:0] && pcnt_q != 11'd0 &&
                            !(conv_plan_valid && conv_plan_ready)) begin
                            tmr_q <= k_tail;
                            st_q  <= T_RUN;
                        end
                    end else begin
                        tmr_q <= k_other + pix_w * kb_w * k_pix;
                        st_q  <= T_RUN;
                    end
                end
                T_RUN: begin
                    if (tmr_q > 32'd1) tmr_q <= tmr_q - 32'd1;
                    else begin
                        wp_q <= 9'd0; wx_q <= 4'd0; wy_q <= 4'd0;
                        wv_q <= 1'b1;
                        st_q <= T_WR;
                    end
                end
                T_WR: begin
                    if (wv_q && write_ready) begin
                        wp_q <= wp_q + 9'd1;
                        if (wx_q + 4'd1 == tw_w[3:0] || (tw_w == 5'd16 && wx_q == 4'd15)) begin
                            wx_q <= 4'd0; wy_q <= wy_q + 4'd1;
                        end else wx_q <= wx_q + 4'd1;
                        if (wp_q + 9'd1 == pix_w) begin
                            wv_q   <= 1'b0;
                            done_q <= 1'b1;
                            st_q   <= T_IDLE;
                        end
                    end
                end
                default: st_q <= T_IDLE;
            endcase
        end
    end
    wire unused_ok = &{1'b0, th_w, wr_target, exp_words_row, stall_q, wpix, pw_step_px, 1'b0};
endmodule
