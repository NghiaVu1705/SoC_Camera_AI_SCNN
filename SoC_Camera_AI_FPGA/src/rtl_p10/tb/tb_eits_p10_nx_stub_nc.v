`timescale 1ns/1ps
// tb_eits_p10_nx_stub_nc - behavioural stand-in of the non-conv executors (ADD / UP2X / MEAN / LIF, contract
// S1.7 hand-off) for the node_exec TB.  nc_start (one cycle) starts a job of k_min..k_max random cycles;
// nc_busy is high while it runs, nc_done_valid is held until nc_done_ready (the executor has acked all its
// writes before it raises done).  The hand-off fields of the last job are kept in l_* for the testbench.
// inj_fault raises a sticky nc_fault with inj_code.
module tb_eits_p10_nx_stub_nc #(
    parameter [31:0]  SEED    = 32'hA11C_E5ED
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         nc_start,
    input  wire [7:0]   nc_node,
    input  wire [3:0]   nc_op,
    input  wire [3:0]   nc_profile,
    input  wire [7:0]   nc_flags,
    input  wire [7:0]   nc_c,
    input  wire [9:0]   nc_h,
    input  wire [9:0]   nc_w,
    input  wire [7:0]   nc_cin,
    input  wire [9:0]   nc_in_h,
    input  wire [9:0]   nc_in_w,
    input  wire [31:0]  nc_src_a_base,
    input  wire [31:0]  nc_src_b_base,
    input  wire [31:0]  nc_dst_base,
    input  wire [31:0]  nc_param_w0,
    input  wire [31:0]  nc_param_w1,
    input  wire [31:0]  nc_param_w2,
    input  wire [31:0]  nc_param_w3,
    input  wire [1:0]   nc_model,
    input  wire [15:0]  nc_frame_id,
    input  wire [839:0] nc_frame_cfg,
    input  wire         nc_state_valid,
    input  wire [1:0]   exec_sel,
    input  wire [1:0]   wr_sel,
    output wire         nc_busy,
    output wire         nc_done_valid,
    input  wire         nc_done_ready,
    output wire         nc_fault,
    output wire [7:0]   nc_fault_code,
    output wire         nc_progress,
    input  wire         inj_fault,
    input  wire [7:0]   inj_code,
    input  wire [15:0]  k_min,
    input  wire [15:0]  k_max,
    output reg  [31:0]  n_jobs,
    output reg  [7:0]   l_node,
    output reg  [3:0]   l_op,
    output reg  [3:0]   l_profile,
    output reg  [7:0]   l_flags,
    output reg  [7:0]   l_c,
    output reg  [9:0]   l_h,
    output reg  [9:0]   l_w,
    output reg  [7:0]   l_cin,
    output reg  [9:0]   l_in_h,
    output reg  [9:0]   l_in_w,
    output reg  [31:0]  l_src_a,
    output reg  [31:0]  l_src_b,
    output reg  [31:0]  l_dst,
    output reg  [31:0]  l_w0,
    output reg  [31:0]  l_w1,
    output reg  [31:0]  l_w2,
    output reg  [31:0]  l_w3,
    output reg  [1:0]   l_model,
    output reg  [15:0]  l_frame,
    output reg  [839:0] l_cfg,
    output reg          l_warm,
    output reg  [1:0]   l_exec_sel,
    output reg  [1:0]   l_wr_sel,
    output reg          bad_start        // nc_start while busy
);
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
    reg [31:0] rnd_q;
    reg [1:0]  st_q;           // 0 idle, 1 run, 2 done pending
    reg [31:0] tmr_q;
    reg        fault_q;
    reg [7:0]  code_q;
    reg        prog_q;
    assign nc_busy       = (st_q != 2'd0);
    assign nc_done_valid = (st_q == 2'd2);
    assign nc_fault      = fault_q;
    assign nc_fault_code = code_q;
    assign nc_progress   = prog_q;
    always @(posedge clk) begin
        if (!rst_n) begin
            rnd_q     <= SEED;
            st_q      <= 2'd0;
            fault_q   <= 1'b0;
            code_q    <= 8'd0;
            prog_q    <= 1'b0;
            n_jobs    <= 32'd0;
            bad_start <= 1'b0;
        end else begin
            rnd_q  <= xs(rnd_q);
            prog_q <= 1'b0;
            if (inj_fault && !fault_q) begin fault_q <= 1'b1; code_q <= inj_code; end
            if (nc_start) begin
                if (st_q != 2'd0) bad_start <= 1'b1;
                l_node <= nc_node; l_op <= nc_op; l_profile <= nc_profile; l_flags <= nc_flags;
                l_c <= nc_c; l_h <= nc_h; l_w <= nc_w; l_cin <= nc_cin; l_in_h <= nc_in_h; l_in_w <= nc_in_w;
                l_src_a <= nc_src_a_base; l_src_b <= nc_src_b_base; l_dst <= nc_dst_base;
                l_w0 <= nc_param_w0; l_w1 <= nc_param_w1; l_w2 <= nc_param_w2; l_w3 <= nc_param_w3;
                l_model <= nc_model; l_frame <= nc_frame_id; l_cfg <= nc_frame_cfg; l_warm <= nc_state_valid;
                l_exec_sel <= exec_sel; l_wr_sel <= wr_sel;
                n_jobs <= n_jobs + 32'd1;
                tmr_q  <= k_min + ((k_max > k_min) ? (rnd_q % (k_max - k_min + 1)) : 0);
                st_q   <= 2'd1;
                prog_q <= 1'b1;
            end
            case (st_q)
                2'd1: if (!nc_start) begin
                    if (tmr_q > 32'd1) tmr_q <= tmr_q - 32'd1;
                    else st_q <= 2'd2;
                    prog_q <= 1'b1;
                end
                2'd2: if (nc_done_ready) st_q <= 2'd0;
                default: ;
            endcase
        end
    end
endmodule
